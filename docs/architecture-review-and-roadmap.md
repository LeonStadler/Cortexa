# Cortexa Architektur-Review und Fundamentplan

Stand: 2026-12-01; geprüfter Ausgangsstand `main`: `a8d5247` (inklusive PR #36); Integrationsbranch enthält diesen Stand.
Status: Umsetzungsplan mit laufender Implementierung. Produktentscheidungen sind mit dem Nutzer abgestimmt; Mess- und Abnahmenachweise werden paketweise ergänzt.

## Aktueller Implementierungsstand

Der Befund weiter unten beschreibt den ursprünglichen `main`-Stand. Auf `refactor/architecture-foundation-next` sind die folgenden Architektur-Slices integriert; neue Mess- und Implementierungsnachweise werden hier fortlaufend ergänzt. Der ASR-Recovery-Checkpoint ist umgesetzt:

- Die produktive Runtime nutzt jetzt `TranscriptionSessionStateMachine` für Start, Aufnahme, Teilresultate, Finalisierung, Zustellung, Fehler und Abbruch. Die Maschine ist ein wertsemantischer `Sendable`-Typ.
- Die Runtime greift auf die Session-State-Machine ausschließlich über `SynchronizedSessionState` zu. Dieser threadsichere Owner liefert konsistente Snapshots und serialisiert synchrone Audio-/Hotkey-Ereignisse. Ein vollständiger Actor-Koordinator bleibt offen; Job-/Journalzustand ist bereits in einen eigenen threadsicheren Dienst ausgelagert.
- Startannahme und Registrierung des Start-Tasks erfolgen jetzt gemeinsam unter dem Session-Lock. Cancel, Toggle und Termination führen die Session-ID ihres Zustands-Snapshots weiter; Audio- und ASR-Callbacks können keine neuere Session übernehmen. ASR-Callbacks sind zusätzlich an Engine-Identität und eine Bindungsgeneration gebunden. `SessionCleanupGate` hält den Neustart gesperrt, bis der Journal-Finish registriert wurde. Vertragstests decken Callback-Invalidierung und die erforderliche Reihenfolge der Cleanup-Sperre ab; ein Runtime-End-to-End-Race-Smoke mit injizierter Engine bleibt offen.
- `SessionSnapshot.acceptsStartTask(sessionID:)` macht die Start-Task-Gültigkeit zu einem `SessionCore`-Vertrag: Nur dieselbe Session im Zustand `armingTarget` darf asynchrone Vorbereitung fortsetzen. `DictationRuntime` prüft diesen Vertrag an Startgrenzen und nach den Warteschritten für Reprocessing, Journal-Finish und Mikrofonberechtigung zusätzlich zur Task-Cancellation; Tests decken fremde Session-IDs, Cancel und bereits gestartete Aufnahme ab.
- Die Status-Projektion aus der Runtime verwendet jetzt `DictationSessionStatusCoordinator`. Session-ID, Generation und Terminalstatus sind nicht länger Teil des allgemeinen Session-Locks; verspätete MainActor-Statusupdates werden weiter anhand von Session und Generation verworfen. `DictationSessionStatusCoordinatorTests` prüfen Wechsel zwischen Sessions und Terminalstatus.
- `MacAppState` führt die frühe Datenwartung jetzt über `AppStartupMaintenanceCoordinator` aus. Der typisierte Bericht erhält die Reihenfolge ausstehende Joblöschungen → verwaiste Audioartefakte → Retention setzen → verwaiste Jobs unterbrechen. Fehler einer unabhängigen Bereinigung überspringen die nachfolgenden Schritte nicht; History-Import und Recovery-Projektion folgen danach weiterhin in der AppShell.
- Die AI-Aufgabenauswahl wird durch `AIProcessingSelectionPolicy` als reine Regel normalisiert. Mindestaufgabe, Intensitätsuntergrenze, Formatkompatibilität für Stil/Anrede und Revisionsziel-Priorität liegen damit außerhalb der Präsentationsklasse; `MacAppState` übernimmt nur geänderte Werte in UI und Einstellungen.
- `AudioCaptureSessionCoordinator` in `AudioCore` besitzt jetzt die Verdrahtung zwischen Capture und begrenzter geordneter Audioverarbeitung einschließlich Überlauf-/Ungültig-Chunk-Routing und Drain des Converter-Tails beim Stop. `DictationRuntime` behält Session-Identität, Zustandsübergänge und die Verarbeitung der Chunks. Contract-Tests prüfen den Stop-/Drain-Vertrag; echte Mikrofon-/Unterbrechungsabnahme bleibt offen.
- `ASRCore` stellt einen neutralen `SpeechRecognitionEngine`-Vertrag bereit; Whisper-, NeMo- und Fluid-Engines implementieren Prepare, Datei-/Streamingtranskription, Cancellation und Ressourcenfreigabe. Eine kleine Factory ordnet Backend-Auswahl den vorhandenen Adaptern zu. Dateibasierter Streamingstart muss von jedem Adapter ausdrücklich implementiert werden und darf keine vollständige Aufnahme im Speicher halten. `DictationRuntime` löst Backend-spezifische Modellkonfiguration und Artefaktpfade getrennt auf, führt Whisper/NeMo und Fluid danach aber durch denselben Prepare-/Reuse-Vertrag. Eine vollständige Capability-Registry und Modellverwaltungstrennung stehen noch aus.
- Der explizite Streamingstart für dateibasierten Abschluss wird von der Runtime genutzt. Whisper hält dabei maximal 45 Sekunden Live-Audio; NeMo hält für diesen Pfad keinen Live-Audiospeicher. `NemoSpeechEngineTests.testFileBackedStreamingDoesNotRetainCapturedAudio` prüft das mit 70 Sekunden synthetischer Chunks direkt am Engine-Puffer; das ist ein Vertragsnachweis und keine RSS-Messung. Fluid gibt bestätigte Fenster frei und meldet einen Verarbeitungsrückstand über 60 Sekunden als Fehler; diese Grenze betrifft den Rückstand, nicht die Aufnahmedauer. Der bisherige eigenständige Streamingabschluss behält seinen vollständigen In-Memory-Vertrag. Kurze Offline-Modell-Smokes und ein synthetischer 30-Minuten-Dateitest für Fluid bestehen. Für Fluid liegt jetzt zusätzlich eine reproduzierbare Kurzlauf-Baseline mit p95 und XCTest-Prozess-Peak-RSS auf Mac16,12 vor; App-/Mikrofonlast, CPU/Energie und vollständige Hardware-Regression bleiben offen.
- Ein Fehlercallback der Live-ASR beendet nun die aktive Sitzung kontrolliert und lässt den bestätigten Audiojob für Recovery erhalten. Fehler aus Final-ASR und anderen Pipeline-Schritten bleiben an ihren jeweiligen `throws`-Pfaden.
- Finalize und Recovery/Reprocessing verwenden dieselbe finale Textpipeline für Normalisierung, Snippets, optionale finale AI und abschließende Bereinigung. Beide behalten ihren eigenen Snapshot- beziehungsweise Session-Einstieg und ihre jeweilige Zustellungsregel.
- `JobPersistence` legt Jobs und Versuche in SQLite ab, speichert einen geheimnisfreien Verarbeitungssnapshot und schreibt Ergebnisrevision plus erfolgreichen Job-/Versuchsstatus transaktional. Ein Job und sein erster Versuch entstehen gemeinsam. Die von Cortexa verwendeten Checkpoint-Schritte stammen jetzt aus `DictationProcessingCheckpointStage`; die SQLite-Spalte bleibt als String offen für Legacy-/zukünftige Werte, während bekannte Raw-Werte vertraglich getestet sind. Online-Backup/Restore prüft SQLite-Integrität; ein expliziter WAL-Checkpoint ist vorhanden.
- SQLite-Schemaversion 5 ergänzt nullable Felder für das finale ASR-Transkript und die erkannte Sprache. Diese Zwischenwerte werden zusammen mit `asr-complete` atomar gesichert und bei Audio- oder Statusupdates erhalten. Eine erfolgreiche Ergebnisrevision löscht Zwischenstände aller Versuche des Jobs in derselben Transaktion; der Abschluss eines Wiederaufnahmeversuchs entfernt also auch die kopierte Payload des Ursprungsversuchs. Das Upgrade von v4 wird vorab gesichert. Die neuen Persistenz- und Recovery-Tests bestehen.
- Die Finalize-Runtime schreibt Sprache und ASR-Rohtext vor der Textpipeline. Nach Prozessabbruch zeigt Recovery „Textverarbeitung fortsetzen“ an und verarbeitet den gesicherten Checkpoint mit dem ursprünglichen Snapshot weiter, ohne automatisch zuzustellen. Ein echter SIGKILL-Test deckt den Absturz direkt nach dem Checkpoint ab; ein SQLite-End-to-End-Test prüft das text-only Resume und das Löschen aller Zwischenpayloads nach erfolgreichem Ergebnis.
- Zustandswechsel von Job und Versuch erfolgen gemeinsam in einer SQLite-Transaktion. Audio-Checkpoints aktualisieren ausschließlich den bestätigten Offset und dürfen ihn nicht zurücksetzen; sie überschreiben weder Abbruchzustand noch Fehlermeldung eines Versuchs.
- Eine unbekannte neuere SQLite-Schemaversion wird vor der Änderung des Journalmodus abgewiesen. Ein Vertragstest überprüft dabei die unveränderten Datenbankbytes; ein vollständiger Downgradevertrag bleibt offen.
- Vor dem Upgrade einer bestehenden älteren SQLite-Schemaversion wird ein mit SQLite kopierter und auf Integrität geprüfter lokaler Snapshot als eigenständige Datei angelegt. Kann die Sicherung nicht erstellt werden, startet das Upgrade nicht. Da sie den gesamten alten Datenbestand enthalten kann, werden interne Schema-Sicherungen vor einer Joblöschung entfernt.
- Erzeugte SQLite-Bestände der Schemaversionen 1 und 2 wurden einschließlich Job und Versuchssnapshot aktualisiert; ihre Sicherungen wurden separat zurückgespielt und geöffnet. Die Prüfung realer Bestandsdateien bleibt offen.
- `AudioCore` journalisiert normalisiertes 16-kHz-Mono-Float32-Audio über eine begrenzte Schreibqueue. Erst nach Dateisynchronisierung und erfolgreichem Metadaten-Checkpoint gilt ein Bereich als bestätigt. Die Runtime bindet den Writer an Aufnahme und Job.
- `AVAudioCaptureService` in `AudioCore` ist jetzt der von der Runtime verwendete Capture-Adapter. Er kopiert Eingabepuffer, serialisiert Konvertierung und Chunk-Verbrauch und begrenzt den ausstehenden Capture-Bestand auf zwei Sekunden im Eingabeformat. Beim Stop werden neue Puffer gesperrt, bereits angenommene Chunks samt Konverter-Tail abgearbeitet und erst danach das Journal abgeschlossen. Bei Überlauf oder Konvertierungsfehlern wird die gebundene Session kontrolliert beendet. Das Ein-Sekunden-Verlustziel unter realer Last und der reale Mikrofon-/Sleep-Wake-Pfad sind noch nicht nachgewiesen.
- Fehlercallbacks eines Audiojournals tragen die ursprüngliche Job- und Session-ID. Ein verspäteter Fehler wird vor dem Abbruch gegen die aktive Session geprüft; ein direkter automatisierter Runtime-Nachweis dieses zeitlichen Randfalls steht noch aus.
- `DurableDictationJobCoordinator` besitzt jetzt SQLite-Repository, aktive Job-/Versuchs-IDs, Audiojournal-Writer, begrenzte Audio-Batches, Checkpoint-Fehler, Retention, Recovery-Abfragen und Lösch-/Cleanup-Abläufe. `DictationRuntime` delegiert diese Verträge, statt die Datenlebenszyklusdetails selbst zu halten. Bestehende AppShell-Integrationstests decken die extrahierten Pfade ab; ein dedizierter Prozessabbruchtest direkt über den neuen Coordinator und ein echter Mikrofon-/Prozessabbruch-Smoke bleiben offen.
- `DictationReprocessingCoordinator` kapselt nun den exklusiven Hintergrundslot, die gespeicherten Audio- und Text-only-Pfade, Snapshot-Nutzung, ASR-/AI-Schritte, Ergebnisrevisionen, Cancellation und Fehlerzustände. `DictationRuntime` fordert bei neuem Diktat weiterhin den Abbruch des Reprocessings an und wartet dessen Abschluss ab, bevor Mikrofonfreigabe und Modellsetup beginnen. Prioritäts-, Crash-Recovery- und Text-only-Smokes bestehen; die breite Modell-/Provider- und Zustellungsabnahme bleibt offen.
- `FinalizeAudioCoordinator` übernimmt beim Stop jetzt den dauerhaften Audioabschluss bis zum rohen ASR-Checkpoint: Audiojournal schließen, `audio-ready` persistieren, finale ASR ausführen und Rohtext/Sprache als Checkpoint sichern. `DictationRuntime` behält Session-Übergänge, Fehler-/Abbruchbehandlung, Live-Insertion-Drain, finale Textpipeline, Ergebnisrevision und Zustellung. SQLite-Integrationstests prüfen die Reihenfolge und dass ein veralteter Session-Kontext keinen Checkpoint in einen neueren Lauf schreibt.
- `FinalTextPipeline` besitzt nun einen gezielten Vertragstest für die gemeinsame Finalisierung: Normalisierung, Snippet-Ersetzung und Entfernung von ASR-Artefakten erfolgen vor dem konfigurierten AI-Bypass; Ergebnistext und Bypass-Grund bleiben damit nachvollziehbar.
- Die Live-AI-Anfragebildung liegt in `LiveTextPipeline`; die Runtime verantwortet weiterhin Generation, Abbruch, Cooldown und Zustellung. Der Vertragstest prüft Live-Stage, Locale, Settings-Snapshot, Kontext, Wörterbuch und unveränderten Ergebnistext.
- Die Berechnung des beim Live-Textaustausch erhaltenen Präfixes verwendet jetzt ausschließlich die getestete Implementierung in `StreamingTextInsertionService`; die doppelte Regel und String-Hilfsfunktion in der Runtime wurden entfernt.
- Wenn ein neues Diktat laufendes Hintergrund-Reprocessing verdrängt, wird Cancellation weiterhin still als erwartete Prioritätsentscheidung behandelt; ein anderer Verarbeitungsfehler wird jetzt vor Fortsetzung des Diktatstarts sichtbar diagnostiziert.
- `DictationRuntimeControlling` verlangt nun für Recovery, Joblöschung, Ergebnisprojektion und Reprocessing explizite Implementierungen. Leere Protocol-Standardwerte können fehlende Persistenzfunktionen nicht mehr als Erfolg erscheinen lassen; Testdoubles deklarieren ihr Verhalten separat.
- `SpeechRuntimeConfigurationResolver` entscheidet Modellfallback, Sprachkompatibilität, installierte Modellverfügbarkeit, ASR-Konfiguration und Profilwerte außerhalb der Runtime. `SpeechRecognitionRuntimeController` besitzt Engine-Instanz, geladene Runtime/Modellkonfiguration, generation-gesichertes Prepare, Callback-Bindung und Freigabe. Auch das Standardmodell-Warmup verwendet jetzt denselben Prepare-Pfad; der Controller meldet den Vorbereitungszustand und kann Warmup vor einem Vordergrundstart abbrechen und geordnet abwarten. Die parallele Prepare-Task-/Generation-Logik in `DictationRuntime` entfällt. Diese behält Session-Policy und Modellartefaktauflösung; Audio-Chunks werden geordnet und begrenzt an die serielle Runtime-Verarbeitung übergeben. Vertragsprüfungen decken Prepare-Sharing, verdrängte Vorbereitung, Engine-Wechsel, verspätete Callbacks und Warmup-Abbruch vor Vordergrundvorbereitung ab; reale Modellfamilien-Smokes bleiben separat erforderlich.
- FluidAudio-Konfiguration wird ebenfalls durch `SpeechRuntimeConfigurationResolver` aufgelöst. Die Runtime führt für alle Modellfamilien denselben Prepare-/Reuse-Pfad aus; Artefaktauflösung und native/verwaltete Modellinstallation bleiben getrennt. Vertragsprüfungen sichern FluidAudio-Sprachgrenzen, stabile Katalog-ID sowie Streaming-/Finalize-Latenzprofile. Reale Modellfamilien-Smokes sind weiterhin separat erforderlich.
- `SpeechModelArtifactLocator` löst Whisper-, NeMo- und Fluid-Modellartefakte zentral direkt anhand der typisierten Modell-Runtime auf. Live-Prepare und Recovery/Reprocess verwenden dieselbe Pfadentscheidung; Whisper nutzt weiterhin das von der Runtime aufgelöste Modellverzeichnis, NeMo den verwalteten Modellcache und Fluid das native Modellbundle. Locator-Vertragstests sichern Dateinamen-, fehlende und unbekannte-Runtime-Fehler. Installation/Entfernung und weitere Laufzeitfähigkeiten bleiben providerbezogene Folgearbeit.
- `ASRConfig.modelID` verwendet in Live- und Recovery-Konfigurationen die stabile Modellkatalog-ID. Dateiname und Dateipfad bleiben getrennte Artefaktinformationen; Whisper- und NeMo-Verarbeitung erhalten weiterhin denselben aufgelösten Modellpfad.
- `ASRConfig` enthält keine Runtime-/Backend-Auswahl mehr. Die Engine-Factory wählt den Adapter direkt anhand von `VoiceModelDescriptor.runtime`; Live- und Recovery-Konfiguration nutzen dieselbe Auswahl. Der aktive Runtime-Typ liegt getrennt vom Inferenzsnapshot, sodass auch der erste NeMo-/Fluid-Modellstart ohne vorheriges Whisper-Prepare den passenden Adapter erzeugt. Älteres serialisiertes `backend` wird beim Lesen ignoriert.
- Das Synchronisieren des gebündelten Whisper-CLI-Runtimes und dessen Prozess-Healthcheck laufen jetzt über einen deduplizierten Hintergrundtask. Ein gleichzeitiger Start aus App-Initialisierung, Lifecycle-Refresh oder erstem Diktat teilt dieselbe geprüfte Runtime. Die Liste installierter Whisper-Modell-Dateien wird pro Konfiguration erneut vom Datenträger gelesen, damit Modellinstallationen und -löschungen im laufenden Prozess sofort berücksichtigt werden.
- NeMo besitzt jetzt einen eigenen `NemoSpeechEngine`-Adapter; `WhisperCppEngine` führt keine NeMo-Prozess- oder Laufzeitpfade mehr aus. Beide implementieren denselben ASR-Vertrag, NeMo behält dateibasierte Transkription, Aufnahmegrenzen und die bisher fehlende Live-Partial-Ausgabe. CLI-Prozess, Ergebnisparser und modellbezogener Zugriff sind separat geprüft; ein echter modellgebundener NeMo-Sprach-Smoke bleibt hardware-/modellabhängig.
- Audio-basierte Wiederverarbeitung speichert rohen ASR-Text und erkannte Sprache sofort am laufenden Versuch. Ein Fehler oder Abbruch in der anschließenden Textpipeline kann denselben Versuchskontext beim nächsten Start ohne erneute ASR-Inferenz fortsetzen; Ergebnisrevisionen löschen den Checkpoint nach erfolgreichem Abschluss.
- Retention-Löschung und Reprocessing teilen einen jobbezogenen Audiojournal-Zugriffslease: Die Retention kann ein Journal nicht zwischen Größenprüfung und WAV-Konvertierung entfernen; unabhängige Jobs bleiben parallel löschbar. Der Lease wird vor jeder nachgelagerten Inferenz freigegeben.
- `VoiceModelDescriptor.runtime` typisiert die bekannte Runtime-Auswahl (Whisper, FluidAudio, NeMo) und unterscheidet fehlende von unbekannten Runtime-IDs. Das gespeicherte `runtimeID` bleibt unverändert und abwärtskompatibel; Installationsmanifest-Prüfungen behalten ihre expliziten gespeicherten Kennungen.
- Der vorhandene Fluid-Live-Smoke kann jetzt per `CORTEXA_NATIVE_SMOKE_MODEL_ID` einzeln je Modell in einem frischen XCTest-Prozess laufen und gibt zusätzlich `ru_maxrss` des Testprozesses aus. `scripts/measure_asr_performance.sh` protokolliert dafür Commit, Mac-Modell, macOS-Version, physischen Speicher und Audio-SHA-256 sowie die vorhandenen Latenzwerte. Der am 2026-12-01 auf Commit `9521aa3` erfolgreich ausgeführte Offline-Kurzlauf ist in `docs/architecture-baseline.md` festgehalten. Er ist ein reproduzierbarer Modellmesspunkt, ersetzt aber keine App-/Mikrofonmessung.
- Der Lifecycle-Refresh bei App-Aktivierung und System-Wake liegt in `AppOperationalRefreshCoordinator`. `MacAppState` übergibt die ausgewählten Runtime-/Onboarding-Zustände; Reihenfolge, Refresh-Grund, FluidAudio-Ausnahme und Prepare-Verhalten sind separat getestet.
- Die Sprachaktivitätserkennung misst normalisiertes Capture-Audio jetzt in `AudioCore.SpeechActivityDetector`. Sie bewahrt die bisherigen RMS-/Peak-Schwellen, die Aktivierung nach zwei lauten Chunks, den schrittweisen Abbau des Streaks durch leise Chunks und kumulative Maximalwerte. Die Runtime verwendet denselben Snapshot weiter nur für das bisherige Live-Gate ohne Textziel und die Filterung verdächtiger finaler Kurztranskripte; Audio wird vor optionalem Preprocessing gemessen.
- Die pausierten Medienplayer werden in `MediaPlaybackService` außerhalb von `DictationRuntime` verwaltet. Der Service merkt nur Player vor, bei denen Cortexa tatsächlich ein `paused`-Ergebnis erhielt; Cleanup setzt nur diese fort und verwirft den Besitzstatus auch bei einem fehlgeschlagenen Resume. Start-/Cleanup-Aufrufpunkte und AppleScript-Best-Effort-Verhalten bleiben bestehen.
- Die finale ASR-Textannahme liegt in `FinalTranscriptAcceptancePolicy`. Platzhalter, Textlängengrenze, Speech-Activity-Schwellen und die bisherige Token-Normalisierung bleiben unverändert; die Runtime liefert nur noch den gelockten Audioaktivitäts-Snapshot.
- Die Klassifikation `SessionState.isRunning`/`isStarting` gehört jetzt zum `SessionCore`-Zustand. `DictationRuntime` verwendet diese zentrale Zustandsbedeutung statt einer eigenen Fallliste.
- Der Capture-Callback übergibt normalisierte Audio-Chunks jetzt ohne synchrones Warten auf `processQueue`. `BoundedAudioChunkDispatcher` bewahrt Reihenfolge und begrenzt ausstehendes Audio auf 32.000 Samples; `stopAudioCapture()` drainiert die Queue, bevor Finalize oder Recovery fortfährt. Bei Überlast wird die Session kontrolliert abgebrochen, nicht still verworfen. Die Begrenzung und Queue-Verträge sind automatisiert geprüft; Mikrofonlast und reale Drop-/Stop-Latenz bleiben Hardware-Abnahmen.
- `FluidSpeechEngine` stellt Partial- und Failure-Callbacks über eine serielle Queue mit Generation-Prüfung zu. Reset invalidiert überholte Events und wartet auf bereits laufende Callbacks, bevor es zurückkehrt; ein Reset aus einem Callback deadlockt nicht. `prepare` wartet auf alte Inferenz und leert Callbacks, bevor das neue Modell installiert wird. Synchrones `releaseResources()` wartet weiterhin nicht auf native Inferenz; die laufende Aufgabe hält ihre Engine-Ressource bis zum Ende und ein nachfolgendes `prepare` wartet darauf.
- Validierung am 2026-11-30: Die vollständige `swift test`-Suite sowie `swift test --filter JournalCrashRecoveryTests` (4 Tests) und `swift test --filter JobPersistenceTests` (28 Tests) bestehen; XcodeGen-Projektcheck und arm64-Debug-App-Build erfolgreich. Der modellabhängige Fluid-Smoke bestand für Phonon-2 und Parakeet Redux einschließlich Reset-aus-Callback/sofortigem Neustart. Prioritäts-, Recovery- und Text-only-Reprocessing-Tests bestehen; die neuen Tests prüfen das ASR-Resume sowie `.historyOnlyNoTarget`. Die neuen Modellresolver-Tests prüfen installierte Sprachfallbacks, Katalogfallback und Übersetzungsgrenzen. Kaltstart des Live-Textes: 0,578 s / 0,672 s; Update-p95: 0,550 s / 0,566 s; warmer erster Partial-Text-p95: 0,036 s / 0,138 s. Das sind lokale Kurzlaufwerte, keine allgemeine Hardware-Baseline und kein Peak-RAM-Nachweis. Der 30-Minuten-Test verwendet wiederholte synthetische Sprache und belegt keine ASR-Qualität oder reale Mikrofonlast.
- Fehler bei Audiokonvertierung oder fehlendem Ausgabepuffer beenden die betroffene aktive Session mit Diagnose; ein leerer Konverterausgang ohne Fehler ist zulässig. Bereits bestätigtes Audio bleibt für Recovery erhalten.
- Der Konverter erhält jeden erfassten Eingabepuffer pro Aufruf höchstens einmal; weitere Eingabeanforderungen melden vorläufig fehlende Daten. Beim regulären Stop und Abbruch wird verzögerte Konverterausgabe vor dem Abschluss des Audiojournals übernommen. Tests mit einem echten 48-kHz-zu-16-kHz-Konverter prüfen Ausgabemenge und leere Aufnahme.
- Ein Integrationstest beendet einen separaten Prozess unmittelbar vor beziehungsweise nach dem SQLite-Audio-Checkpoint. Nach erneutem Öffnen werden nur bestätigte Samples verwendet, der laufende Versuch als unterbrochen markiert und ein vorheriges Ergebnis bleibt sichtbar. Weitere Abbruchpunkte und das Verlustziel unter realer Aufnahmelast sind noch nicht nachgewiesen.
- Beim Start werden aktive Jobs als unterbrochen markiert und SQLite-Ergebnisse mit der bestehenden History abgeglichen. Eine Recovery-Sektion zeigt Jobs und ermöglicht manuelles Reprocessing oder Verwerfen. Mit bestätigtem Audio wird ASR erneut ausgeführt, sofern kein gesicherter `asr-complete`-Checkpoint vorliegt. Ein vorhandener ASR-Checkpoint setzt die finale Textpipeline ohne erneute Spracherkennung fort; ohne Audio kann ein versioniertes gespeichertes Endtranskript weiterhin Snippets und finale Text-AI durchlaufen. Dafür entsteht eine neue Ergebnisrevision mit dem gespeicherten Snapshot und ohne automatische Zustellung. Reine Legacy-History ohne Verarbeitungssnapshot wird nicht als reproduzierbar angeboten.
- Der Startabgleich markiert verwaiste Jobs und Versuche transaktional ohne feste Listenbegrenzung. Die Recovery-Abfrage liest das Audioverzeichnis einmal und aktive Ergebnis-IDs mit einer SQLite-Abfrage, bevor sie unnötige Detailabfragen für abgeschlossene Jobs ohne Audio oder Ergebnis überspringt; für sehr große Bestände fehlt noch eine paginierte Darstellung.
- Ein neues Diktat reserviert die Session, fordert eine laufende Wiederverarbeitung zum Abbruch auf und wartet auf deren Ressourcenfreigabe, bevor es Modell und Aufnahme startet. Die Wiederverarbeitung prüft Cancellation zwischen Konvertierung, ASR, AI und Ergebnisablage; unterbrochene Versuche bleiben nachvollziehbar. Bereits laufende native Inferenz muss ihren sicheren Abbruchpunkt erreichen, bevor das Diktat startet.
- Die bisherige macOS-JSON-History wird über SQLite-Schemaversion 3 einmalig, transaktional und mit stabilen IDs in abgeschlossene Jobs überführt. Bereits in SQLite vorhandene IDs werden als kanonisch behandelt. Ein dauerhafter Importmarker verhindert Wiederholung; die alte JSON-Datei wird erst entfernt, nachdem alle nichtleeren Einträge in der SQLite-Projektion nachgewiesen sind. Anschließend ist SQLite die maßgebliche History; die JSON-Datei wird nicht weiter parallel beschrieben.
- Vor dem Import wird eine lokale, zugriffsgeschützte Kopie der JSON-Quelle angelegt und byteweise überprüft. Bei veränderter Quelle bleibt diese erhalten. Da die Sicherung den gesamten alten Verlauf enthält, werden solche internen Migrationssicherungen vor dem Löschen eines beliebigen Verlaufseintrags entfernt. Solange die alte Quelle noch existiert, wird Löschen mit einem Hinweis verweigert.
- Taucht nach abgeschlossenem Import erneut eine alte JSON-History auf, prüft SQLite jeden nichtleeren Eintrag gegen alle gespeicherten Ergebnisversionen. Neue oder abweichende Einträge stoppen den Import mit einem Hinweis und erhalten die Quelldatei samt Sicherung. Die History zeigt lesbare Einträge beider Quellen; bei gleicher ID zeigt sie vorläufig die alte Variante und bewahrt die SQLite-Version. Ein automatischer Konfliktabgleich oder ein unterstützter Downgrade ist damit noch nicht implementiert.
- Die History liest aktive Ergebnisversionen und zugehörige Versuchsmetadaten über eine gemeinsame SQLite-Abfrage unabhängig von der Anzahl neuerer Jobs. Sie zeigt Ergebnisse auch während oder nach einer unterbrochenen Wiederverarbeitung; zum Löschen markierte Jobs werden nicht angezeigt.
- SQLite-Schemaversion 4 ergänzt einen terminalen Löschzustand. Ausstehende Joblöschungen werden beim App-Start fortgesetzt; Datenbanktrigger verhindern, dass verspätete Versuche oder Ergebnisversionen einen zum Löschen markierten Job wieder aktivieren.
- Der App-Start entfernt jetzt erkannte `.f32`-Journale ohne zugehörigen Job sowie temporäre Finalisierungs-WAVs. Journale bestehender Jobs und unbekannte Dateien bleiben erhalten. Eine laufende Aufnahme oder Wiederverarbeitung blockiert diese Bereinigung.
- `DictationConfigurationSnapshotFactory` baut den gespeicherten, geheimfreien Versuchssnapshot aus expliziten effektiven Einstellungen. ASR-, Audio-, Snippet-, Dictionary-, AI- und Promptwerte werden separat getestet, bevor die Runtime ihn beim Jobstart dauerhaft ablegt.
- Der normale Stop wartet auf den Live-ASR-Abschluss, liest dann ausschließlich das bestätigte Float32-Audiojournal und finalisiert über dateibasierte ASR. Die blockweise WAV-Umwandlung bewahrt Float32-Präzision und verwendet den Audio-Settings-Snapshot; Reprocessing nutzt denselben Float32-Pfad. Im dateigestützten Livepfad sind Whisper- und Fluid-Audiospeicher begrenzt; Fluid bricht bei mehr als 60 Sekunden unbearbeitetem Rückstand kontrolliert ab. Der eigenständige In-Memory-Streamingvertrag bleibt vollständig. Messungen des realen Spitzen-RAMs und der Rückstandsgrenze auf unterstützter Hardware stehen aus.
- Erfolgreiche Läufe verwenden jetzt die getrennte Audio-Aufbewahrung „nach Verarbeitung“, sieben Tage, 30 Tage oder dauerhaft. Der Standard löscht erst nach gesichertem Ergebnis; Retention bezieht sich auf die aktive Ergebnisversion. Unterbrochenes Audio bleibt erhalten. Crash-Injection, Fehlerfortsetzung und die Abgleichverträge für Uninstaller/Diagnose sind noch offen.
- Live-AI wartet nicht mehr blockierend auf ein Semaphore. Ein separater `LiveInsertionCoordinator` koalesziert veraltete Updates, bewahrt Sequenz-/Sessiongenerationen, cancelt kooperativ überholte Provideraufrufe und wird vor dem finalen Abschluss abgearbeitet. Abbruch und Cleanup invalidieren alte Generationen auch ohne nachfolgende Anfrage; verspätete Invalidierungen lassen eine neuere Session unberührt. Die letzte Einfügestelle verwirft auch Ergebnisse, die während eines wartenden Zustellungsaufrufs überholt wurden. Der Audiojournal-Abschluss teilt gleichzeitige Finish-Aufrufe und liefert ihnen dasselbe Ergebnis.
- Ein FluidAudio-Reset verwirft Resultate der alten Sessiongeneration, blockiert den neuen Lauf aber nicht dauerhaft, wenn native Inferenz noch ausläuft. Der Adapter serialisiert den Folgelauf nach dem alten Decode. Ein realer Offline-Smoke mit lokaler TTS-Audiodatei hat Reset und Folgestart für Phonon-2 und Parakeet Redux geprüft.
- `DictationTextProcessor` kapselt jetzt reine Normalisierung und ASR-Artefaktbereinigung außerhalb der Runtime. Live- und Finalize-Aufrufe verwenden denselben getesteten Dienst; Snippet- und Zustellungsregeln bleiben davon getrennt.
- Der Produktdeployment-Zielstand ist in SwiftPM und XcodeGen auf macOS 26 gesetzt; der iOS-Deployment-Stand gemeinsamer Ziele bleibt getrennt.
- Die UserDefaults-Schlüssel liegen nur noch an einer Stelle in `MacAppPreferencesStore.Keys`; Laden und Speichern verwenden denselben Schlüsselvertrag. Für die aktive Sprachmodell-Dauer bleibt ein Legacy-Lesepfad erhalten, weil eine frühere Extraktion zeitweise einen abweichenden Schlüssel verwendete. Gezielte Tests decken den kanonischen Schlüssel und die Legacy-Wiederherstellung ab.
- Abgeleitete Menüleisten-, Status-, Berechtigungs-, Modell- und Verarbeitungskonfigurationen sind aus `MacAppState` in `MacAppState+Presentation.swift` verschoben. Die Werte bleiben berechnete Projektionen; Laufzeit-, Persistenz- und Controller-Ownership ist davon nicht verändert.

Noch nicht abgeschlossen sind insbesondere Validierung an realen Bestandsdateien und älteren SQLite-Schemaversionen, Crash-Injection an Datei-/Metadaten-Grenzen, vollständige Lösch- und Uninstaller-/Diagnoseverträge, begrenzte ASR-Speichernutzung über die gesamte Diktatdauer, explizite Zustellung aus Recovery, App-/Mikrofonmessungen mit p50/p95/Peak-RAM und Queue-Rückstand, Modellqualitätsabnahme mit repräsentativen Sprachdaten sowie die strukturelle Aufteilung von `DictationRuntime` und `MacAppState`. Der aktuelle Modell-Kurzlauf ergänzt die bisherige Fluid-Baseline, deckt diese übrigen Abnahmen aber nicht ab. Das Vorhandensein von SQLite- und Audiojournal-Code allein gilt nicht als Abschluss der zugehörigen Issues.

Offline-ASR-Smoke am 2026-11-30 mit einer synthetischen, lokal erzeugten 6,41-Sekunden-WAV-Datei (16-kHz mono; keine Netzwerkanfrage): Phonon-2 erste Live-Ausgabe 0,580 s, Live-Update-p95 0,540 s, Warmstart-p95 0,037 s; Parakeet Redux 0,681 s, 0,548 s und 0,116 s. Beide Modellverträge einschließlich Reset/Folgestart bestanden. Ein separater 30-Minuten-Test mit wiederholtem synthetischem TTS-Audio lief mit beiden Modellen erfolgreich durch (26,399 s Testlaufzeit); er prüft lange Dateien und Zeitgrenzen, aber keine Erkennungsqualität über vielfältige Sprachinhalte.

Zusätzlicher isolierter Fluid-Live-Smoke am 2026-11-30 auf Mac16,12 (arm64, 24 GiB RAM, macOS 27.2.1), Commit `474b2be`, lokale englische TTS-WAV mit SHA-256 `1c4f6b6b233e6cf4d42e8d6da9be5db973add40e23ab821e3bc1e7e1fc25205c`: Phonon-2 erste Ausgabe 0,554 s, Update-p95 0,533 s, warmer Partial-p95 0,030 s, XCTest-Prozess-Peak-RSS 347 MiB; Parakeet Redux 0,629 s, 0,534 s, 0,108 s und 1.277 MiB. Beide Modell-Smokes bestanden mit modellbezogenem Erwartungstext. Diese Werte sind ein lokaler Kurzlaufvergleich, kein Nachweis für Peak-RAM oder p95 der installierten App unter realer Mikrofonlast.

Validierung des dokumentierten Stands am 2026-11-06: vollständige Swift-Test-Suite ohne Fehler; modellabhängige ASR-Smoke-Szenarien wurden mangels bereitgestellter Modelle/Test-Audios übersprungen. Der macOS-Debug-App-Build war erfolgreich; Xcode meldete dabei, dass die installierte CoreSimulator-Version für diese Xcode-Version veraltet ist. Der App-Launch, manuelle Mikrofon-/Ziel-App-Tests, DMG-Installation und Performance-Messungen sind damit nicht nachgewiesen.

## Ziel und Grenze

Dieses Dokument beschreibt den aktuellen Aufbau und einen geordneten Refactor, damit die bestehende Cortexa-App wartbar, performant, lokal-first und nach Abbrüchen verlässlich bleibt. Es bereitet Erweiterungen durch stabile interne Grenzen vor, implementiert aber keine Meeting- oder Wissensfunktionen.

Issue [#28](https://github.com/LeonStadler/Cortexa/issues/28) ist das Umsetzungsfundament. #24 (Dokumentationsbibliothek), #25 (RAG), #26 (MCP/Agenten) und #27 (optionale iCloud-Synchronisierung) bleiben nachgelagert. Issue [#16](https://github.com/LeonStadler/Cortexa/issues/16) ist ein späterer, deutlich größerer Meeting-Anwendungsfall und kein Bestandteil dieses Refactors. #17 darf weiterhin nur Chat-Completion-Provider für Textnachbearbeitung ergänzen.

## Kurzbefund

Die Paketgrenzen sind bereits sinnvoll: `ASRCore`, `FluidASRMac`, `AudioCore`, `SessionCore`, `SnippetCore`, `AIProcessingCore`, `TextTargetMac` und `CapabilityCore` kapseln wesentliche Fähigkeiten. Es braucht keinen allgemeinen Workflow- oder Agenten-Framework-Neubau.

Die größte strukturelle Schwäche liegt oberhalb dieser Module. `apps/macos/AppShell/MacAppState.swift` (2.005 Zeilen) und `DictationRuntime.swift` (2.062 Zeilen) tragen viele Verantwortlichkeiten und greifen über Closures, Controller und gemeinsam gehaltenen Laufzeitstatus ineinander. Die AppShell sollte Komposition, UI-Zustand und Aufruf von Use Cases verbinden; sie sollte Pipeline-Schritte und dauerhafte Jobzustände nicht selbst besitzen.

Die Session-State-Machine definiert und testet Invarianten im Speicher; eine Verwendung von `TranscriptionSessionStateMachine` durch die AppShell ist im geprüften Quellstand nicht vorhanden. Die Runtime verwaltet ihren Zustand separat. Die beiden Diktatpfade leiten Audio in den ASR-Laufzeitpfad; aus dem Code ist kein dauerhaft gespeicherter, wiederherstellbarer Aufnahmejob ersichtlich. Die History speichert nur abgeschlossene Texte. Deshalb kann ein App-Neustart einen laufenden oder fehlgeschlagenen Diktatjob nicht zuverlässig fortsetzen.

## Änderungen seit der ersten Aufnahme

Zwischen `4d2d561` und `4dbc918` wurden 31 versionierte Dateien mit 1.002 hinzugefügten und 80 entfernten Zeilen geändert. Die vorherigen lokalen Planungsdateien wurden erhalten.

- PR #35 / Issue #34 ergänzt Phonon-2 und Parakeet Redux über das neue SwiftPM-Ziel `FluidASRMac` und die exakt gebundene Abhängigkeit FluidAudio `0.17.7`.
- Native Core-ML-Bundles besitzen revisionsgebundene Dateimanifeste mit Größen und SHA-256-Prüfung; Modellkatalog, Installation, Entfernung und Sprachkompatibilität wurden erweitert.
- Native Modelle werden vor Aufnahmebeginn geladen und vorgewärmt. Live-Verarbeitung nutzt überlappende Fenster; das finale Transkript verarbeitet weiterhin die gesammelten Samples.
- Die jüngste Änderung beschreibt Live-Einfügung genauer: simulierte Tastatur gilt für finale Zustellung; Live-Patches erfolgen per AX beziehungsweise bestehendem Paste-Pfad.
- Das Paket verwendet nun Swift-Tools 6.2, aber Sprachmodus 5. Das XcodeGen-App-Projekt setzt weiterhin `SWIFT_VERSION: 5.10`. Tools-, SDK-, Sprachmodus- und Deployment-Version sind getrennte Verträge und gemeinsam abzugleichen.

Die neuen Modelle werden als bestehende Produktfunktion geschützt. Architekturarbeit darf ihre Vorbereitung, Sprachwahl, Live-Kadenz, installierten Bundles und Offline-Nutzung nicht zurücksetzen.

## Ist-Architektur

| Bereich | Vorhandener Aufbau | Bewertung |
| --- | --- | --- |
| macOS Oberfläche und App-Zustand | SwiftUI/Menu-Bar-App in `apps/macos/AppShell`; `MacAppState` bindet Einstellungen, Controller, Lifecycle und Laufzeit zusammen | Funktionsfähig, aber übergroße Zustands- und Kompositionsdatei erschwert Änderungen und isolierte Verträge |
| Laufzeit | `DictationRuntime` koordiniert Start, Aufnahme, Streaming, ASR, Textaufbereitung, AI-Aufruf, Einfügen, Fehler und Cleanup | Hauptkopplung; Live- und Finalize-Verhalten sind nicht als getrennte, persistente Pipelines modelliert |
| Fachmodule | SwiftPM-Ziele für ASR, Audio, Session, Snippets, AI-Textverarbeitung, Textziel und Capability-Profiling | Gute Basis; vorhandene Protokolle weiterverwenden, neue Grenzen nur dort einführen, wo Ownership oder Verträge fehlen |
| Native ASR | `FluidASRMac` implementiert Phonon-2 und Parakeet Redux über FluidAudio | Adaptergrenze ist vorhanden; Erstellung, Prepare und Fehlerbindung sind noch in der AppShell verankert |
| iOS | Host-App und Keyboard-Extension mit App-Group-Sharing | Separater Produktpfad; in diesem Refactor nur Deployment-/Shared-Core-Kompatibilität beachten |
| Konfiguration | überwiegend `UserDefaults`, teils codierte JSON-Werte; API-Secrets im separaten Keychain-Pfad | Nutzerpräferenzen sind persistent, aber kein unveränderlicher Snapshot eines konkreten Laufs |

Der Produktvertrag setzt macOS 26. `apps/macos/WisprLocalMac/project.yml` und die SwiftPM-Plattformdefinition müssen damit abgeglichen werden; die Mindestversion gemeinsamer iOS-Pakete bleibt separat und darf nicht durch macOS-Frameworks angehoben werden.

## Persistenzvertrag heute

| Daten | Aktueller Speicher / Lebensdauer | Konsequenz |
| --- | --- | --- |
| Einstellungen | `UserDefaults`; komplexe Provider-/Override-Werte teils JSON-codiert | Einstellungen können zwischen Läufen geändert werden; ein laufender Job friert sie nicht dauerhaft ein |
| API-Schlüssel | macOS Keychain | Richtige Trennung von Secrets und normaler Konfiguration; Job-Snapshots dürfen keine Schlüssel enthalten |
| Transcript-History | `Application Support/WisprLocal/transcript-history.json`; atomarer, gehärteter Schreibpfad; begrenzte Anzahl und wählbare Retention | Enthält fertige Transkripte, aber weder Audio noch Zwischenstände oder Schrittstatus |
| Snippets/Wörterbuch | separate lokale JSON-Dateien mit gehärteter Persistenz | Einzelne Speicherverträge ohne gemeinsamen Migrations- oder Löschkoordinator |
| Audit-/Debug-Logs | lokale Dateien mit Rotation bzw. Diagnosefunktionen | Kein Job-Ledger; Logs sind keine zuverlässige Quelle für Recovery |
| Sessionzustand | `SessionCore` enthält die getestete `TranscriptionSessionStateMachine`; die Runtime verwendet sie inzwischen über `SynchronizedSessionState` für Übergänge und Snapshots | In-Memory-Zustand ist vereinheitlicht und synchronisiert; Actor-Koordinator, dauerhafte Recovery und Trennung weiterer Runtime-Statusfelder stehen noch aus |
| Audio | Audio-Chunks gehen während der Aufnahme in den Streaming-/ASR-Pfad; finale WAV-Erzeugung materialisiert Samples in einer Datei | Kein dauerhaftes Audioartefakt oder bestätigter Chunk-Checkpoint für Reprocessing ist im Diktatvertrag sichtbar |

History-Löschen entfernt Einträge aus der JSON-Datei. Da der aktuelle Vertrag keine Job-Artefakte daran bindet, ist dies konsistent für History, aber kein allgemeiner Löschvertrag für aufgenommene oder verarbeitete Jobs. Dateirechte und atomare Writes sind Schutzmaßnahmen, keine Verschlüsselung im Ruhezustand.

## Verarbeitung heute

1. Start bindet Berechtigungen und fokussiertes Textziel, Session-Konfiguration, Audio-Capture und ASR.
2. Live-Diktat verarbeitet fortlaufende Segmente, stabilisiert committed text und mutable tail, wendet Snippets und optional Live-AI an und aktualisiert die Einfügung.
3. Finalize stoppt Audio/ASR, normalisiert den finalen Text, wendet Snippets, optional finale Chat Completion und Zustellung an.
4. Erfolgreiche finale Transkripte gehen in die History. Fehler werden über Runtime-/UI-Diagnostik gemeldet und die Session bereinigt.
5. Recovery nach einem Stop-Fehler versucht aktuell, verfügbaren Text aus dem laufenden Prozess zu retten. Das ist kein Neustart-resistenter Wiederaufnahmevertrag.

AI-Verarbeitung ist bereits sinnvoll als optionale Textnachbearbeitung gekapselt. `AIProcessingService` entscheidet, ob sie läuft, und erhält Rohtext-Fallback bei Fehlern. Diese Fähigkeit bleibt auf Chat Completion begrenzt; es gibt keinen Grund, jetzt Embedding-, Tool- oder Agenten-Abstraktionen vorzuziehen.

## Qualität, Performance und Sicherheit

### Wartbarkeit und Verträge

- Zwei ~2.000-Zeilen-Dateien sind das größte Review- und Änderungsrisiko. Refactor entlang Verantwortlichkeiten und Verhalten, nicht durch mechanisches Aufteilen in viele Kleinstdateien.
- `MacAppState` verwendet injizierte Controller, Closure-Zugriffe und Laufzeit-Callbacks. Das erleichtert punktuelle Tests, macht aber Zuständigkeit und Fehlerweitergabe über Modulgrenzen schwer sichtbar.
- Der Zustand einer Session und ihre Idempotenz-IDs leben nur im Speicher. Sie schützen nicht gegen Neustart, wiederholte Zustellung nach Recovery oder konkurrierende Speicherung.
- Persistenzfehler bei History werden diagnostiziert; Präferenzspeicher verwenden an mehreren Stellen `try?`/Guard und können Fehler verschlucken. Im Refactor müssen kritische Job-/Artefaktfehler explizit, benutzerverständlich und diagnostizierbar sein.

### Performance

- Es gibt Capability-Profiling und Messwerte für finale Einfügung, jedoch keinen dokumentierten, vergleichbaren End-to-End-Baselinevertrag für Live, Finalize, AI und Recovery.
- History wird als vollständiges Array-JSON gespeichert; dies ist für heutige begrenzte History einfach, aber kein geeignetes Job-Ledger für große, erneut zu verarbeitende Audiojobs.
- WAV-Erzeugung konvertiert und puffert Samples vor dem atomaren Schreiben vollständig im Speicher. Für kurze Diktate ist das pragmatisch; lange Jobs brauchen Streaming-/Chunk-Artefakte statt eines zweiten vollständigen Audio-Puffers.
- Vor struktureller Performance-Arbeit zuerst Stufenzeiten, Speicherhochpunkt und p50/p95 auf derselben Hardware für repräsentative kurze/lange Läufe aufnehmen. Keine Speichertechnologie allein aufgrund vermuteter Skalierungsprobleme einführen.

### Sicherheit und lokaler Datenfluss

- Lokale ASR und Speicherung sind Standard; Netzwerk ist für Modell-Downloads/Updates oder ausdrücklich gewählte Remote-AI relevant.
- Remote-Chat-Completion sendet Text an den konfigurierten Anbieter. Diese Grenze muss in Pipeline/Jobzustand sichtbar bleiben und darf nicht als lokale Verarbeitung dargestellt werden.
- Provider-Secrets sind im Keychain gespeichert und gehören nie in Präferenz-Snapshots, Job-Artefakte, Diagnoseexporte oder Prompts.
- Transkripttext wird nicht als Diagnoseinhalt protokolliert; Audit-Metadaten beschreiben Ereignisse. Diese Trennung muss ein Wiederaufnahme-/Reprocess-Feature erhalten.
- Lokale Dateihärtung, atomare Writes und Quarantäne schützen Integrität/Dateizugriff, ersetzen aber weder ein konsistentes Löschmodell noch Encryption-at-rest. Für diesen lokalen Diktat-Refactor wird keine neue Verschlüsselungsarchitektur vorausgesetzt.

## Zielverträge für Issue #28

### Begrenzte Pipeline-Typen

Keine dynamische Workflow-Engine. Drei feste, typisierte Abläufe reichen:

| Pipeline | Schrittfolge |
| --- | --- |
| Live | Capture/Staging → Preprocessing → Streaming-ASR → Stabilisierung → Snippets → optionale AI auf veränderlichem Tail → inkrementelle Zustellung → Finalisierung/History |
| Finalize | Capture/Staging → Preprocessing → finales ASR → Normalisierung → Snippets → optionale AI → genau definierte Zustellung → Abschluss/History |
| Recovery/Reprocess | vorhandenes Audio oder Transcript laden → gültigen Startpunkt anhand Artefakt-/Konfigurationsversion wählen → fehlende Schritte ausführen → Vorschau oder explizit freigegebene Zustellung |

Einstellungen wählen optionale Schritte beim Start. Ein Job hält einen versionierten Snapshot der wirksamen, nicht geheimen Konfiguration. Spätere Settings-Änderungen verändern keinen bereits laufenden oder wartenden Job.

### Dauerhafter Job- und Artefaktvertrag

- Jede Aufnahme erhält eine stabile Job-ID und einen expliziten Zustand wie `capturing`, `processing`, `interrupted`, `failed`, `readyForReview` oder `completed`.
- Nur erfolgreich geschriebene und bestätigte Audio-Chunks gelten als gesichert. Checkpoints verweisen auf vorhandene Artefakte und die letzte abgeschlossene Pipeline-Stufe.
- Job-Metadaten, Schritte, Fehlerklasse, sichere Retry-Information und Konfigurationssnapshot sind versioniert. Geheimnisse, flüchtiger UI-Zustand und der gebundene Accessibility-Textziel-Handle werden nicht serialisiert.
- Zwischenartefakte (Audio, Rohtranskript, finaler Text) sind getrennt identifizierbar und können mit ihrem Job vollständig aufbewahrt, exportiert oder gelöscht werden.
- Ein Verarbeitungsschritt darf idempotent wiederholt werden. Persistente Zustellung und externe UI-Einfügung sind getrennt: nach unklarem Insert-Ergebnis niemals automatisch erneut einfügen; erst Vorschau/Bestätigung.
- Raw-Text bleibt bei optionalem AI-Fehler erhalten und sichtbar als Fallback. Remote-Aufruf ist im Job als externer Datenfluss erkennbar.

### Speicherentscheidung als Vorbereitung

Zuerst konkreten Umfang und Zugriffsmuster messen. Für ein dauerhaftes Job-Ledger ist eine kleine transaktionale SQLite-Metadatendatenbank plus separate, atomar verwaltete Audio-/Artefaktdateien eine passende Kandidatin. Sie ist eine Architekturentscheidung für #28 erst nach Prüfung von Backup, Migration, Korruptions-Recovery, macOS-Ziel und Fehlersemantik. Audiodaten und große Inhalte gehören nicht als BLOBs in die Metadatenbank. Repository-Protokolle sollen Dateiformat/SQLite aus Use Cases heraushalten, aber keine weitere generische Storage-Abstraktion einführen.

## Vorgeschlagene Modulgrenzen

- **AppShell**: SwiftUI, Menüleisten-/Settings-Zustand, Berechtigungspräsentation, Composition Root. Delegiert Aktionen an Use Cases.
- **Dictation orchestration**: Start/Stop und Auswahl der festen Pipeline, Fehlerübersetzung und Cancellation. Kein View-Code und keine direkte JSON-/SQLite-Logik.
- **Session/Job domain**: unveränderliche Job-ID, Snapshot, Zustandsübergänge, Checkpoint-Regeln und Wiederholbarkeit in testbarem Core-Code.
- **Capture/ASR/Transform**: bestehende Audio-, ASR-, Snippet-, Capability- und AI-Module bleiben Fähigkeiten. Sie erhalten konkrete Inputs und geben Artefakte/Ergebnisse zurück.
- **Delivery**: Einfügen, Clipboard und Vorschau als separater, expliziter Abschluss. Keine automatische Wiederholung einer möglicherweise schon erfolgten Einfügung.
- **Persistence**: Job-/Artefakt-Repositories und Migration/Retention/Löschung. Secrets bleiben bei Keychain-Services; Providerkatalog bleibt auf Text-Chat-Completion.

Die neue Grenze ist gerechtfertigt, wenn sie einen konkreten Ownership- oder Lebenszyklusvertrag prüfbar macht. `MacAppState` und `DictationRuntime` werden dann schrittweise entlang dieser Grenzen verkleinert, bei gleichbleibendem bestehenden Nutzerverhalten.

## Unverhandelbarer Funktionserhalt

Vor Extraktion wird aus Code, bestehenden Tests und realer Bedienung eine versionierte Verhaltensmatrix erstellt. Beabsichtigte Änderungen an fehlerhaftem Verhalten erhalten einen eigenen Befund mit Vorher/Nachher-Abnahme. Umbenennungen sind kein Grund, Einstellungen, Berechtigungen, installierte Modelle oder persönliche Inhalte zurückzusetzen.

Die fallbezogene Matrix aus vorhandenem Testnachweis und noch erforderlichen Geräte-/Modell-Smokes ist in [architecture-baseline.md](architecture-baseline.md) dokumentiert. Sie ist bewusst unvollständig, wo der aktuelle Quellstand oder reale Abnahme noch keinen Beleg liefert; offene Nachweise werden nicht als bestandene Verträge behandelt.

| Vertragsgruppe | Zu erhaltende Fälle |
| --- | --- |
| Aufnahme | Toggle/Hold/Cancel, mehrfaches Start/Stop, Mikrofonwechsel/-entzug, Stille, Sleep/Wake, App-Ende |
| Modellwahl | alle installierbaren Modell-IDs, globaler Standard und Sprach-Overrides, Auto-Sprache, explizite Übersetzung, Qualitätsprofile, fehlende/inkompatible Modelle |
| Modellressourcen | Download/Retry/Abbruch, Größen-/Hashprüfung, Vorwärmen, Warmhaltezeit, Modellwechsel, Entfernen während/zwischen Läufen, externe gegenüber verwalteten Runtimes |
| Live | aktuelle Patch-Semantik, committed prefix/mutable tail, Überschneidungen, Snippets, Live-Rewrite-Scope, AI-Kadenz und vorhandene Unterdrückung eines zweiten finalen AI-Passes |
| Finalize | vollständiges Audio, finale Normalisierung/Snippets/AI, Dictionary-Hints, erkennbare Rohtext-Ausgabe bei AI-Ausfall |
| Zustellung | AX, simulierte Tastatur, Clipboard-only, erlaubter Paste-Pfad, Clipboard-Restore, Auto-Send, kein Ziel und verzögertes Ziel, Fokuswechsel |
| Nutzerdaten | History und Aufbewahrung, Kopieren/Export/Löschen, Snippets und Dictionary einschließlich Import/Export, Keychain und Provider-Konfiguration |
| App | Menüleiste, Settings-Suche, DE/EN, Onboarding, Dock/Login, Permissions, Medien-Pause/Resume, Diagnose, Deinstallation und Distribution |

Die aktuelle Zielwahl wird zunächst charakterisiert: `FinalTranscriptDeliveryService` kann nach fehlgeschlagenem Live-Ziel ein neues Fokusziel auflösen. Die Dokumentation spricht teilweise von unveränderlicher Zielbindung. Dieser Widerspruch muss vor einer Verhaltensänderung entschieden werden; der Refactor darf ihn nicht still in die eine oder andere Richtung auflösen.

## Konkrete technische Baustellen

| Befund im Quellstand | Auswirkung / erforderlicher Schnitt | Nachweis vor Abschluss |
| --- | --- | --- |
| `WhisperEngine` wird auch von Fluid implementiert; `DictationRuntime` prüft konkrete Engine-Typen und bindet Fluid-Fehler gesondert | Neutraler ASR-Vertrag, Factory und einheitliche Ereignisse; Modellwahl aus der UI von Engine-Erzeugung trennen | Dieselben Vertragsszenarien mit Whisper, NeMo und Fluid |
| Synchrone Modelllade-API, asynchrones Fluid-Vorwärmen außerhalb des Protokolls | Explizite asynchrone Prepare-/Run-/Cancel-/Release-Grenzen statt zusätzlicher Typprüfungen je Provider | Modellwechsel und Abbruch während Vorbereitung ohne verspätete Aktivierung |
| `NSLock`, Dispatch-Queues, Tasks und `@unchecked Sendable` in derselben Runtime; synchrone Semaphore-Brücken in Whisper-Prozess-/Callback-Pfaden | Eigentümer für jeden veränderlichen Zustand bestimmen; verbleibende synchrone Brücken einzeln begründen oder asynchronisieren; Lifecycle zuerst serialisieren | kein blockierendes Warten auf MainActor/Audio-Pfad; keine alten Callbacks nach Sessionwechsel; Prozessabschluss und Callback-Lebensdauer bleiben korrekt |
| `DictationRuntime` betrieb eigenes `AVAudioEngine`/Konverter-Handling neben `AudioCore` | Capture, Konvertierung, begrenzten Rückstau und Konverter-Tail in `AVAudioCaptureService` bündeln; Runtime konsumiert 16-kHz-Mono-Chunks | Paket-/Runtime-Tests bestehen; reale Aufnahme-, Permission-, Sleep/Wake- und Lastabnahme bleiben offen |
| Fluid hält das Aufnahmeaudio in `samples`; Whisper ebenfalls mit modellabhängigen Limits | Dauerhaftes Audioartefakt, begrenzte Arbeitspuffer und backendbezogene Langlaufstrategie; Limits niemals still abschneiden | gemessene RAM-Grenze, vollständiges finales Transcript, nachvollziehbare Dauerfehler |
| `TranscriptionSessionStateMachine` hat Tests, aber keine AppShell-Aufrufer; Runtime hält eigenen Sessionzustand | Core-Invarianten an die echte Laufzeit anbinden; eine autoritative Laufzustandsquelle plus dauerhafte Job-/Versuchszustände | Start/Stop/Cancel/Fehler/Neustart stimmen zwischen UI und Repository überein |
| History mutiert UI-Zustand vor `save`; Speicherfehler bleiben Diagnosen | gespeicherten und nur flüchtigen Zustand unterscheidbar machen; kritische Persistenzfehler sichtbar | Disk-full-/Schreibschutzfall erzeugt keine falsche Speichern-/Löschbestätigung |
| Smoke-Tests für echte native Modelle verlangen Umgebungsvariablen und überspringen ohne Fixtures | schneller CI-Vertragstest und bewusst gestartete echte Modellmatrix getrennt ausweisen | Bericht nennt ausgeführt/übersprungen pro Modell und Szenario |
| Historische Release-/Sparkle-Annahmen bleiben in Issues und Werkzeugen neben dem aktuellen offenen DMG-Pfad | aktive, optionale und abgelöste Pfade kennzeichnen; erst nach Entscheid entfernen | aktueller Release-Pfad bleibt reproduzierbar; keine ungewollte Einstellung verschwindet |

Die Tabelle belegt Code-Strukturen und Testbedingungen, keine gemessenen Deadlocks, Performance-Regressionswerte oder bereits reproduzierten Datenverluste.

## Architekturentscheidungen vor der Implementierung

Die folgenden Entscheidungen werden im bestehenden Dokument mit Entscheidung, Begründung, Konsequenz und Gegenoption festgehalten. Separate ADR-Dateien sind erst sinnvoll, wenn die Entscheidung eigenständig umfangreich wird.

| ID | Empfehlung | Status |
| --- | --- | --- |
| A01 | modularer Monolith mit vorhandenen SwiftPM-Zielen; zusätzliche Ziele nur für echte Abhängigkeits-/Testgrenzen | Beschlossen |
| A02 | macOS 26 als App-Mindestziel; SDK, Swift-Tools und Sprachmodus explizit unterscheiden | Beschlossen; technische Angleichung Teil von #46 |
| A03 | AppShell ist Komposition/Präsentation; Orchestrierung kennt weder SwiftUI noch konkrete Provider | Beschlossen |
| A04 | ein serieller Eigentümer für Session-/Modell-Lifecycle; UI auf MainActor; Provider erhalten isolierte Adapter | Beschlossen; Isolationsgrenzen werden anhand der tatsächlichen Adapter validiert |
| A05 | typisierte Live-/Finalize-/Recovery-Pfade mit Schrittresultaten statt konfigurierbarer DAG-/Plugin-Engine | Beschlossen |
| A06 | gemeinsamer ASR-Vertrag mit expliziten Fähigkeiten, Prepare, Cancellation und Ressourcenfreigabe | Beschlossen; #37 |
| A07 | SQLite-Metadaten plus getrennte Dateiartefakte; vorhandene kleine Einstellungs-/Content-Stores nicht pauschal migrieren | Beschlossen; #39 |
| A08 | Streaming-Audiojournal mit bestätigtem Checkpoint; Audio-Retention getrennt vom Transcript-Text | Beschlossen; #41 und #45 |
| A09 | Wiederaufnahme startet nur Verarbeitung; externe Textzustellung nach unklarem Ausgang verlangt explizite Nutzerhandlung | Sicherheitserfordernis; aktuelle Fokussemantik zu klären |
| A10 | Chat Completion bleibt eigener Textvertrag; ASR-, Modellinstallations- und UI-Verträge werden nicht mit Agentenfähigkeiten vermischt | Scope-Vorgabe |
| A11 | Swift-6-Concurrency schrittweise pro Modul aktivieren; `@unchecked Sendable` nur mit geprüftem Eigentums-/Lockvertrag | Beschlossen; Fremdbibliotheksgrenzen bleiben Prüfpunkt |
| A12 | technische Legacy-Namen bleiben bei Bundle-ID, Keychain, App-Support und App-Group bis zu einer getesteten Migration erhalten | Beschlossen |

Bestätigte Plattformentscheidung vom 2026-10-29: macOS 26 ist die verbindliche Mindestversion. Das MacBook Air M4 mit 24 GB RAM des Nutzers ist ein Referenzgerät und keine Mindesthardware. Cortexa soll auch auf anderen unterstützten Macs funktionieren; Ressourcenanforderungen und Verfügbarkeit werden je Modell bewertet. Eine pauschale RAM-Untergrenze von 8 oder 24 GB wurde nicht festgelegt. Der aktuelle öffentliche arm64-Vertriebsweg bleibt bis zu einer eigenen Entscheidung maßgeblich.

```mermaid
flowchart TB
    UI[SwiftUI / Menu-Bar / Settings] --> UC[Diktat-Use-Cases]
    UC --> RUN[Session- und Pipeline-Koordination]
    RUN --> CAP[Audio-Capture und Preprocessing]
    CAP --> ART[Audiojournal / Artefakte]
    RUN --> MODELS[ASR-Modell-Lifecycle]
    MODELS --> W[Whisper / NeMo Adapter]
    MODELS --> F[Fluid Adapter]
    RUN --> TXT[Normalisierung / Snippets / optionale Chat Completion]
    RUN --> DB[Job-Repository / Checkpoints]
    RUN --> DEL[Delivery / AX / Clipboard]
    DB --> VIEW[Job- und History-Projektion]
    VIEW --> UI
```

Das Diagramm beschreibt Verantwortlichkeiten, nicht jeweils ein neues Paket oder eine neue Basisklasse. Plattformadapter dürfen Klassen sein; Domain-Regeln und Transformationen bleiben bevorzugt Werte und reine Funktionen.

## Job-, Audio- und Fehlerlebenszyklus

Eine stabile Job-ID bezeichnet den Inhalt; eine Versuch-ID bezeichnet eine Verarbeitung mit einer bestimmten Modell-/Pipelineversion. Reprocessing darf ein vorhandenes Ergebnis erst nach erfolgreichem Abschluss ersetzen oder als neue Revision daneben ablegen. Nutzertext und Rohtranskript sind unterscheidbar.

1. **Anlegen:** Job, Pipelineversion und effektive Konfiguration speichern. Modell-ID, installierte Modellrevision, Sprache und Vorverarbeitung sind Teil der Provenienz. Keychain-Secrets und AX-Handles bleiben außerhalb.
2. **Aufnehmen:** Audio in begrenzten Chunks sicher übernehmen und lokal schreiben. Echtzeit-Audiocallback enthält weder Datenbankzugriff noch AI, Hashprüfung oder blockierende Dateioperation. Überlast oder voller Datenträger führen zu sichtbarem, kontrolliertem Stop; bestätigte Daten bleiben erhalten.
3. **Bestätigen:** Dateichunk vollständig schreiben, konsistent abschließen, danach Metadaten/Checkpoint veröffentlichen. Datenbank und Dateisystem sind keine gemeinsame atomare Transaktion: Startup-Abgleich behandelt verwaiste Dateien und fehlende Artefakte explizit. Ein Rename allein ist keine vollständige Garantie gegen Stromverlust; die gewünschte Dauerhaftigkeit und ihr I/O-Budget werden gemessen.
4. **Verarbeiten:** Stufen lesen stabile Artefakte und schreiben neue Ergebnisse vor Promotion. Nur abgeschlossene Stufen erhalten einen gültigen Checkpoint. Ein Modellwechsel erzeugt einen neuen Versuch; erforderliche ASR-Stufen werden erneut ausgeführt.
5. **Abbrechen:** Cancellation ist pro Versuch idempotent. Ressourcen erst freigeben/Modell entfernen, wenn alle betroffenen Tasks oder Subprozesse beendet sind. Bewusstes Verwerfen und unbeabsichtigtes App-Ende haben getrennte Semantik.
6. **Wiederherstellen:** offene Jobs beim Start als unterbrochen kennzeichnen, Artefakte prüfen, fortsetzbare Stufen anbieten. Keine stille Remote-Anfrage oder automatische Einfügung aus einem unterbrochenen Job.
7. **Löschen:** Job zunächst als nicht ausführbar/löschend markieren, aktive Versuche stoppen, abhängige Artefakte entfernen, Löschabschluss persistieren. Fehler und Neustart setzen denselben Löschvorgang fort. Bereits laufende Tasks dürfen keinen gelöschten Job neu anlegen.
8. **Aufbewahren/exportieren:** getrennte Regeln für Audio, Rohtext, finale Texte, temporäre Artefakte und Diagnose. Vom Nutzer extern gespeicherte Exporte können nicht automatisch zurückgerufen werden. Löschzusagen beziehen sich auf verwaltete lokale Kopien; keine Behauptung forensisch sicherer SSD-Löschung.

Fehler sind mindestens nach Berechtigung, Audioquelle, Modell/Runtime, Ressource/Datenträger, Persistenz, Provider/Netzwerk, Cancellation und Zustellung unterscheidbar. Nur sichere, vorübergehende Fehler werden begrenzt wiederholt. Delivery wird nicht blind wiederholt. Providerdiagnosen enthalten Status und technische Kontextdaten in bereinigter Form; Schlüssel, Authorization-Header, Audio und private Prompts werden nicht geloggt.

## Arbeitspakete mit überprüfbarem Abschluss

Issue #28 bleibt das Dach. Die Teil-Issues enthalten Scope, Abhängigkeiten und Abnahmekriterien. Umsetzung läuft auf `refactor/architecture-foundation`; thematische Arbeiten werden als abhängige Draft-PRs in einen gemeinsamen Integrations-PR zusammengeführt.

| Paket | Inhalt und betroffene Grenzen | Abschluss / Gate |
| --- | --- | --- |
| P0 Bestand und Backlog ([#46](https://github.com/LeonStadler/Cortexa/issues/46)) | Funktionsmatrix, bestehende Tests, offene Issues, aktive Release-/Buildpfade, kompatible Datenstände und Baseline erfassen | aktuelle Build-/Smoke-Ergebnisse und ausgeführte Modelltests dokumentiert; Alt-Befunde reproduziert oder als unbestätigt markiert |
| P1 Plattform und Toolchain | `Package.swift`, XcodeGen, generierte Projekte, CI und Release: macOS 26; Abhängigkeiten/Sprachmodi/Architektur arm64 abgleichen | Paket-/App-Build, Projekt-Drift-Check und Launch-Smoke; iOS-Shared-Core darf nicht versehentlich Fluid/macOS-APIs importieren |
| P2 Laufzeit-/Datenverträge ([#38](https://github.com/LeonStadler/Cortexa/issues/38)) | Job/Versuch, effektiver Snapshot, Pipeline-/Modellrevision, Fehler- und Ereignistypen; bestehende Builder wiederverwenden | Live/Finalize-Verhalten zunächst gleich; fehlende/ungültige Zustandsübergänge eindeutig behandelt |
| P3 Modell-Lifecycle ([#37](https://github.com/LeonStadler/Cortexa/issues/37)) | neutrale ASR-Adapter/Factory, Prepare/Prewarm, Ereignisse, Laufzeitbelegung, Download-/Remove-Synchronisation | alle Modellfamilien starten/stoppen/wechseln/entladen; Cancellation und alte Callbacks verändern keinen neuen Lauf |
| P4 Capture und Scheduling | `AudioCore` als Aufnahmeadapter; sichere Buffer-Ownership, begrenzte Queues, Priorität von Diktat gegenüber Hintergrundarbeit | Adapter ist in die produktive Runtime eingebunden und Vertrags-/Runtime-Tests bestehen; reale Hardware-, Sleep/Wake-, Überlast- und RAM-Messungen fehlen weiterhin |
| P5 Persistenz und Migration ([#39](https://github.com/LeonStadler/Cortexa/issues/39), [#41](https://github.com/LeonStadler/Cortexa/issues/41)) | Job-Repository, Audiojournal, Checkpoints, Schema, Startup-Abgleich, Disk-full und Quarantäne | Prozessabbruch an Schreibgrenzen übersteht Neustart; bestehende History/Settings/Modelle bleiben lesbar; Migration wiederholbar |
| P6 Pipeline-Extraktion ([#40](https://github.com/LeonStadler/Cortexa/issues/40)) | Live/Finalize-Schritte aus Runtime herausziehen, asynchrone Textverarbeitung, Snapshot statt globaler Reads | gleiche Text-/Snippet-/AI-/Delivery-Verträge für alle vorhandenen Kombinationen; keine unbegrenzte AI-Aufrufwarteschlange |
| P7 Recovery und Reprocessing ([#42](https://github.com/LeonStadler/Cortexa/issues/42)) | Jobansicht, unterbrochene Versuche, Retry ab gültiger Stufe, Textnachbearbeitung separat erneut ausführen | nach Neustart auffindbar; fehlt Audio/Modell/Provider wird konkret erklärt; kein doppeltes Insert/Auto-Send |
| P8 Datenlebenszyklus ([#45](https://github.com/LeonStadler/Cortexa/issues/45)) | Retention/Export/Löschung samt Zwischenartefakten, Modellressourcen und Uninstaller-Verträgen | deterministische Löschmatrix, Fehler-/Crash-Fälle und Quell-/Ableitungsbeziehungen nachgewiesen |
| P9 UI-Zustand und Composition ([#43](https://github.com/LeonStadler/Cortexa/issues/43)) | `MacAppState` in fachliche Zustandsbesitzer/Projektionen und Composition Root zerlegen; Settings/Provider-UI anbinden | DE/EN, Keyboard/Accessibility, Menüinteraktion, Hotkeys und Onboarding ohne Regression; keine unnötigen globalen UI-Updates |
| P10 Concurrency und Performance ([#44](https://github.com/LeonStadler/Cortexa/issues/44)) | modulweise geprüfte Sendability/Isolation, verbleibende blockierende Brücken und Kopien beseitigen, Warm-/Kaltpfade optimieren | vereinbarte p95/RAM-Grenzen, keine neuen Warnklassen und nachvollziehbare Ressourcenfreigabe |
| P11 Abschluss und Legacy | bewiesene Altlasten entfernen, Doku/Issues konsolidieren, Version/Changelog am Ende | echte Ziel-App-Matrix, Offline-Smoke aller freigegebenen Modellfamilien, sauberer Release-Kandidat; Veröffentlichung separat freigeben |

Abhängigkeiten: P0 → P1/P2 → P3/P4 → P5/P6 → P7/P8 → P9/P10 → P11. Einzelne Arbeiten innerhalb der Pakete können vorgezogen werden, wenn ihre Verhaltens- und Migrationsverträge bereits stabil sind. Neue Produktfunktionen dürfen diese Kette nicht verdeckt erweitern.

## Performance- und Testvertrag

Messungen verwenden dieselbe Hardware, denselben Audioinhalt, gleiche Modellrevision/Settings und getrennte kalte/warme Läufe. Erst Baseline, dann konkrete Budgets beschließen. Ein universeller Geschwindigkeitswert über unterschiedliche Modelle ist kein valider Vergleich.

- Messen: Start bis Aufnahmebereitschaft, erster brauchbarer Live-Text, Alter des Live-Textes, Stop bis finales Ergebnis, Stop bis Zustellung, Modell-Prepare/Unload, p50/p95, Peak-RAM, CPU/Energie sowie Queue-Rückstand.
- Skalierung: kurze Diktate und die gemeinsam gewählte maximale Jobdauer, wiederholte Sessions, viele History-Einträge, langsamer Datenträger/wenig freier Platz und Speicherknappheit. Inferenz-RAM wird je Backend getrennt von der Audiojournal-/Pipeline-Speichernutzung bewertet.
- Mathematische Größenordnung: 16-kHz-Mono-Float32 benötigt ohne weitere Kopien 64.000 Byte/s, also ungefähr 230 MB/h. PCM16 benötigt die Hälfte. Damit ist die Entscheidung zu Original-/normalisiertem Audio, Kompression und Retention produktrelevant.
- Schnelle CI: existierende Tests und gezielte reine Zustands-/Transformationsverträge; nur die durch den Umbau entstehenden Lücken ergänzen.
- Integrationsprüfung: reale lokale Repository-/Dateisystem-/Migrationsabläufe mit Crash- und Fehlerpunkten; kein Mock als Ersatz für Dauerhaftigkeit.
- Modellprüfung: Whisper, NeMo und beide Fluid-Modelle mit synthetischen/licenzierten DE-/EN-Audios, Auto-/Sprachgrenzen, Stille und Langlauf. Fehlende Testassets führen zu explizit fehlendem Nachweis, niemals zu einer behaupteten grünen Offline-Abnahme.
- Delivery-Abnahme: TextEdit, Notes, VS Code, Browserfeld und die vom Nutzer benannten Ziel-Apps; Fokuswechsel, Auswahlersetzung, Clipboard, Auto-Send und Permission-Entzug praktisch prüfen.
- Gates pro umgesetztem Paket: `swift build`, betroffene Tests, `generate_macos_xcodeproj.sh --check` bei Projektänderung und passender macOS-Build-/Launch-Smoke. Release-Gates bleiben zusätzlich erforderlich.

## Bestandsmigration und Rückfallmöglichkeit

Der Migrationsumfang beschränkt sich auf tatsächlich benötigte Daten. History kann in ein neues Ledger überführt oder als kompatibler Altbestand gelesen werden; Snippets, Dictionary und Einstellungen müssen nicht allein wegen einer neuen Job-Datenbank umziehen.

Vor der Migration wird ein validierter lokaler Sicherungsstand angelegt. Import bewahrt IDs, Zeitstempel, Texte und Settings; eine wiederholte Migration erzeugt keine Duplikate. Erst nach erfolgreicher Validierung wird der neue Speicher aktiviert. Alte Quellen werden nicht vorzeitig entfernt. Beschädigte Daten werden mit klarer Fehlermeldung erhalten/quarantänisiert statt leer überschrieben.

Rollback muss unterscheiden: vor erster neuer Schreiboperation ist Rückkehr zur alten Version einfach; nach neuen Jobs braucht es einen verlustfreien Rückexport oder eine klare Versionssperre. Ein altes Backup blind zurückzuspielen würde neue Inhalte verlieren und ist kein zulässiger automatischer Rückfall. Modelle, Bundle-ID, Keychain-Service und technische Storage-Namen werden nur mit eigenem Migrationsnachweis geändert.

## Offene Alt-Issues systematisch bereinigen

Die ursprüngliche GitHub-Suche am 2026-10-29 lieferte offene Issues #1–#28. Offener Status beweist weder einen heutigen Defekt noch fehlende Implementierung. Issue #28 und #27 erhielten Architekturentscheidungen als Kommentare; #37–#47 wurden als abgegrenzte Architektur- und Zukunftspakete angelegt. Kein bestehendes Issue wurde allein aufgrund dieser Zuordnung geschlossen.

| Issues | Behandlung im Plan |
| --- | --- |
| #28, #37–#46 | Architektur-Dach und abgegrenzte Fundamentarbeit; P0 #46 muss vor den Runtime-Paketen abgeschlossen sein |
| #9, #10, #11, #13 | in Permission-, ASR-, Delivery- und Textverarbeitungsverträge aufnehmen; verbleibende echte Fehler separat reproduzieren |
| #7, #20, #21, #22, #23 | vorhandene Implementierungen/Tests mit Akzeptanzkriterien abgleichen; alte Fixbeschreibung oder geänderter Distributionsansatz allein rechtfertigt noch kein Schließen |
| #3, #6, #15 | Doku-, Build-/CI- und Legacy-Bereinigung mit P0/P1/P11 verbinden |
| #5, #12, #14 | reale Abnahme, notwendige UI-Korrekturen und Onboarding erhalten; vollständiges UI-Redesign separat entscheiden |
| #19 | Uninstaller ist bereits vorhanden; vollständigen Kriterien-/Datenlebenszyklusnachweis prüfen |
| #1, #4, #8 | aktuelle Open-Source-DMG-Distribution gegenüber früherem Signing-/Sparkle-Ziel entscheiden; überholte Anforderungen kommentieren statt unbemerkt in den Architekturumbau einzuführen |
| #2 | iOS-Zielumfang klären; keine automatische iOS-Produktionsfreigabe aus erfolgreichem Shared-Core-Build ableiten |
| #17 | bestehende Chat-Completion-Provider erhalten; neue Provider nur mit eigener Abnahme und ohne den Fundamentplan aufzublähen |
| #18 | kleine optionale Repositorypflege; kein Architekturblocker |
| #16, #24–#27, #47 | spätere Produkte; erst nach Abnahme des Fundaments weiter konkretisieren; #47 dokumentiert das spätere Hauptfenster/Dashboard |

Bei bereits gut beschriebenen Issues Ergänzungen als Kommentar, keine Neuschreibung ihrer Historie. Schließen erst nach Zuordnung zum relevanten Commit/PR und nachgewiesenen Kriterien oder ausdrücklichem Produktentscheid „abgelöst/nicht vorgesehen“.

## Kleine Verbesserungen innerhalb des Umbaus

Direkt zugehörig sind eine verständliche Recovery-Liste, Schritt-/Fehlerstatus, gezieltes Wiederholen der Textnachbearbeitung, bessere Download-/Prepare-Abbruchzustände, bereinigte Diagnosefelder und sichtbare Speicherfehler. Sie gehören zum jeweiligen Vertrag und werden dort geprüft. Eine Such-/Filterfunktion für den Verlauf ist nur bei Zustimmung zum UI-Umfang eine kleine Ergänzung. Weitere Modelle, Provider oder Ausgabemodi werden nicht allein deshalb aufgenommen, weil ihre Implementierung kurz erscheint.

## Getroffene Entscheidungen und verbleibende Gates

Folgende Produktentscheidungen sind im gemeinsamen Architekturprogramm gesetzt. Messwerte und technische Gates werden in P0 erhoben und nicht vorab erfunden.

| Frage | Empfehlung / Einfluss |
| --- | --- |
| Plattform / Referenzhardware | Beantwortet: macOS 26 verbindlich; MacBook Air M4/24 GB nur Messreferenz, kein Hardwareminimum; Ressourcenanforderungen je Modell |
| Audio-Retention | Erfolg standardmäßig löschen; konfigurierbar: 7 Tage, 30 Tage oder dauerhaft; fehlerhafte/unterbrochene Jobs bis Recovery oder explizitem Verwerfen behalten |
| App-Ende / Cancel | Cancel erhält bestätigte Daten; ⌘Q fragt zwischen Fertigstellen, Sichern und Beenden oder Weiterarbeiten |
| Diktat und Hintergrundlast | interaktives Diktat hat Vorrang; keine parallelen schweren ASR-Jobs |
| Zustellung | bei verlorenem ursprünglichen Ziel History speichern und explizite Zustellung anbieten; unklare Zustellung nie automatisch wiederholen |
| Audio für Reprocessing | normalisierte 16-kHz-Mono-Float32-Samples vor veränderlicher Vorverarbeitung journalisieren; Original-Geräteformat nicht zusätzlich archivieren |
| Zukunfts-Sync | später CloudKit einschließlich Audio, aber keine Sync-Implementierung im aktuellen Umbau; #27 erhält diese Zielrichtung |
| UI | Menüleiste bleibt Schnellzugriff; jetzt nur Recovery-/Statusansichten. Hauptfenster/Dashboard ist Issue #47 |
| Architektur-Delivery | Issues zuerst; thematische Agenten-/Draft-PRs und gemeinsamer Integrations-PR |
| Sicherheitsnachweis | lokale Dateirechte/Keychain erhalten; keine zusätzliche Verschlüsselung als Nebenwirkung von SQLite versprechen |

Verbindlich offene technische Ergebnisse: P0-Performance-Baseline, bestätigte Dauerhaftigkeit/Crash-Verlustfenster, konkrete p95- und RAM-Grenzen sowie Nachweis aller real unterstützten ASR-Pfade. Diese Werte folgen aus Messungen und bleiben bis dahin offene Gates.

## Bewusst außerhalb dieses Plans

Keine Meeting-Datenmodelle/-Bibliothek, Sprecher-Diarization, persönliche Dokumentationsbibliothek, RAG/Embeddings, MCP-Server/-Client, Agenten-Integration (einschließlich Hermes AI), neue Providerfähigkeiten jenseits Chat Completion oder iCloud-Sync. Diese Ideen müssen den heutigen Daten-/Pipeline-Vertrag später nutzen, sind aber kein Grund, die heutigen Core-Module vorab um abstrakte Erweiterungspunkte zu ergänzen.
