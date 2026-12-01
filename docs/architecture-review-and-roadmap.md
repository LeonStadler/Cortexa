# Cortexa Architektur-Review und Fundamentplan

Stand: 2026-12-01; geprüfter Ausgangsstand `main`: `a8d5247` (inklusive PR #36); Integrationsbranch enthält diesen Stand.
Status: Umsetzungsplan mit laufender Implementierung. Produktentscheidungen sind mit dem Nutzer abgestimmt; Mess- und Abnahmenachweise werden paketweise ergänzt.

## Aktueller Implementierungsstand

Der Befund weiter unten beschreibt den ursprünglichen `main`-Stand. Auf `refactor/architecture-foundation-next` sind die folgenden Architektur-Slices integriert; neue Mess- und Implementierungsnachweise werden hier fortlaufend ergänzt. Der ASR-Recovery-Checkpoint ist umgesetzt:

- Die produktive Runtime nutzt jetzt `TranscriptionSessionStateMachine` für Start, Aufnahme, Teilresultate, Finalisierung, Zustellung, Fehler und Abbruch. Die Maschine ist ein wertsemantischer `Sendable`-Typ.
- Die Runtime greift auf die Session-State-Machine ausschließlich über `SynchronizedSessionState` zu. Dieser threadsichere Owner liefert konsistente Snapshots und serialisiert synchrone Audio-/Hotkey-Ereignisse. `DictationSessionLifecycleCoordinator` besitzt inzwischen die asynchronen Cancel-/Abort-/Cleanup-Abläufe; Start/Stop und weitere Lifecycle-Entscheidungen bleiben noch in `DictationRuntime`. Job-/Journalzustand ist in einen eigenen threadsicheren Dienst ausgelagert.
- Die Start-Task-Registry wurde mit Cancel-/Abort-/Cleanup in `DictationSessionLifecycleCoordinator` zusammengeführt; `DictationStartTaskCoordinator` entfällt. Sessiongebundene Registrierungs-IDs schützen vor verspätetem Abschluss einer ersetzten Task. Drei gezielte Tasktests und die Runtime-Lifecycle-Integrationstests bestehen. Der Actor besitzt noch nicht die Start-/Stop-Abläufe selbst; #38 bleibt offen.
- Startannahme und Registrierung des Start-Tasks erfolgen jetzt gemeinsam unter dem Session-Lock. Cancel, Toggle und Termination führen die Session-ID ihres Zustands-Snapshots weiter; Audio- und ASR-Callbacks können keine neuere Session übernehmen. ASR-Callbacks sind zusätzlich an Engine-Identität und eine Bindungsgeneration gebunden. `SessionCleanupGate` hält den Neustart gesperrt, bis der Journal-Finish registriert wurde. Vertragstests decken Callback-Invalidierung und die erforderliche Reihenfolge der Cleanup-Sperre ab; ein Runtime-End-to-End-Race-Smoke mit injizierter Engine bleibt offen.
- `SessionSnapshot.acceptsStartTask(sessionID:)` macht die Start-Task-Gültigkeit zu einem `SessionCore`-Vertrag: Nur dieselbe Session im Zustand `armingTarget` darf asynchrone Vorbereitung fortsetzen. `DictationRuntime` prüft diesen Vertrag an Startgrenzen und nach den Warteschritten für Reprocessing, Journal-Finish und Mikrofonberechtigung zusätzlich zur Task-Cancellation; Tests decken fremde Session-IDs, Cancel und bereits gestartete Aufnahme ab.
- Der Übergang von `armingTarget` zu `recording` muss jetzt ausdrücklich angenommen sein, bevor die Runtime Recording-Status, Sessionaktivität oder Start-Sound veröffentlicht. Gewinnt Cancel das Race nach Beginn der Capture-Aktivierung, behandelt der Startpfad den abgelehnten Übergang als Cancellation und führt keine falsche Recording-Projektion aus.
- Auch die Zuweisung oder Entfernung des Textziels im Startpfad hängt jetzt vom angenommenen `targetAvailabilityChanged`-Übergang ab. Wenn Cancel zuerst den Zustand terminalisiert, werden keine Ziel-/Wartezustände veröffentlicht und keine neue wartende Einfügeschleife gestartet.
- Ein abgelöster ASR-Prepare-Vorgang wechselt jetzt vor dem Warten auf seine Cancellation in einen explizit drainenden Zustand. Seine Generation kann währenddessen kein Modell mehr übernehmen; parallele Prepare-Aufrufe warten auf das Ende des alten Adapterzugriffs und starten erst danach mit der aktuellen Auswahl.
- `DictationRuntimeAdapters` macht die Capture- und ASR-Adapter zu expliziten Composition-Root-Abhängigkeiten; die produktive Fabrik liefert weiterhin AVAudioCaptureService sowie Whisper-/NeMo-/Fluid-Engines. Tests können jetzt die echte Runtime mit kontrolliertem Capture und Engine betreiben. Integrationstests prüfen Cancel während der Capture-Aktivierung und einen Live-ASR-Fehlercallback bis zur Fehlerprojektion und Bereinigung. Reale Mikrofon-/Hardware-Smokes und ein erfolgreicher Lauf über reale Engine-Callbacks bleiben separat offen.
- Die Runtime-Adapter injizieren jetzt auch Clipboard-Schreiben. Ein erfolgreicher Finalize-Integrationstest durchläuft die echte Runtime mit Capture-/ASR-Testadaptern, persistiert das Ergebnis nach SQLite und bestätigt die konfigurierte Clipboard-Zustellung, ohne das System-Clipboard zu verändern. Das ist ein Pipeline-/Persistenzvertrag, kein Modellqualitäts- oder Hardware-Smoke.
- Die Status-Projektion aus der Runtime verwendet jetzt `DictationSessionStatusCoordinator`. Session-ID, Generation und Terminalstatus sind nicht länger Teil des allgemeinen Session-Locks; verspätete MainActor-Statusupdates werden weiter anhand von Session und Generation verworfen. `DictationSessionStatusCoordinatorTests` prüfen Wechsel zwischen Sessions und Terminalstatus.
- Der Statusvertrag von Runtime über Event-Bridge bis zur AppShell ist jetzt `DictationRuntimeStatus` statt eines freien Strings. `idle` und `error` sind typisiert terminal; `recording` und `preparingSpeechModel` bleiben aktive beziehungsweise nichtterminale Zustände. Sichtbare englische Statuswerte und die vorhandene lokale UI-Kopie bleiben erhalten.
- `MacAppState` führt die frühe Datenwartung jetzt über `AppStartupMaintenanceCoordinator` aus. Der typisierte Bericht erhält die Reihenfolge ausstehende Joblöschungen → verwaiste Audioartefakte → Retention setzen → verwaiste Jobs unterbrechen. Fehler einer unabhängigen Bereinigung überspringen die nachfolgenden Schritte nicht; History-Import und Recovery-Projektion folgen danach weiterhin in der AppShell.
- Die AI-Aufgabenauswahl wird durch `AIProcessingSelectionPolicy` als reine Regel normalisiert. Mindestaufgabe, Intensitätsuntergrenze, Formatkompatibilität für Stil/Anrede und Revisionsziel-Priorität liegen damit außerhalb der Präsentationsklasse; `MacAppState` übernimmt nur geänderte Werte in UI und Einstellungen.
- Die Auswahl-Dialoge für Sprachmodelle und unterstützte Fähigkeiten verwenden jetzt `VoiceModelCapabilityPromptPresenter`: `MacAppStateModelCapabilities` berechnet weiterhin kompatible Modelle und pausierte Optionen, der AppKit-Adapter baut ausschließlich die Dialoge und gibt eine typisierte Nutzerauswahl zurück. Der Revisionsschutz sowie Installation, Einstellungen und Sprach-Overrides bleiben in der AppShell-Koordination.
- `AudioCaptureSessionCoordinator` in `AudioCore` besitzt jetzt die Verdrahtung zwischen Capture und begrenzter geordneter Audioverarbeitung einschließlich Überlauf-/Ungültig-Chunk-Routing und Drain des Converter-Tails beim Stop. `DictationRuntime` behält Session-Identität, Zustandsübergänge und die Verarbeitung der Chunks. Contract-Tests prüfen den Stop-/Drain-Vertrag; echte Mikrofon-/Unterbrechungsabnahme bleibt offen.
- `DictationAudioIngestionCoordinator` speist einen bereits verarbeiteten Chunk nur dann an ASR weiter, wenn `SessionCore` den zugehörigen `.audioChunk`-Übergang angenommen hat. Damit wird ein Chunk, dessen Capture-Verarbeitung vor Stop begonnen, aber erst nach dem Übergang zu `finalizing` fortgesetzt wurde, nicht mehr nachträglich in den schließenden ASR-Lauf geschrieben. Der gezielte Vertragstest bestätigt zugleich, dass der Chunk im Audiojournal erhalten bleibt. Ein echter Mikrofon-/Stop-Race-Smoke bleibt offen.
- Die finale Textpipeline darf nur in `finalizing` oder `inserting` weiterarbeiten. `DictationRuntime` prüft diesen SessionCore-Vertrag nach asynchronen Finalisierungsschritten und verlangt einen angenommenen `.finalSegment`-Übergang, bevor das Ergebnis gespeichert oder zugestellt wird. Ein zwischenzeitlicher Fehlerzustand kann dadurch keinen verspäteten ASR-/Textabschluss mehr in eine Zustellung umwandeln; explizites Cancel bleibt als Cancellation klassifiziert.
- `DictationFinalTextUseCase` verbindet jetzt den bestätigten finalen ASR-Checkpoint mit einem unveränderlichen Textverarbeitungs-Input, prüft den Sessionzustand vor und nach optionaler AI und führt den angenommenen `.finalSegment`-Übergang aus. `DictationRuntime` bereitet den Session-Snapshot vor und behält Ergebnispersistenz, Zustellung und UI-Projektion. Recovery/Reprocess verwendet weiterhin dieselbe `FinalTextPipeline` mit den gespeicherten Versuchseinstellungen.
- `ASRCore` stellt einen neutralen `SpeechRecognitionEngine`-Vertrag bereit; Whisper-, NeMo- und Fluid-Engines implementieren Prepare, Datei-/Streamingtranskription, Cancellation und Ressourcenfreigabe. Eine kleine Factory ordnet Backend-Auswahl den vorhandenen Adaptern zu. Dateibasierter Streamingstart muss von jedem Adapter ausdrücklich implementiert werden und darf keine vollständige Aufnahme im Speicher halten. `DictationRuntime` löst Backend-spezifische Modellkonfiguration und Artefaktpfade getrennt auf und führt die Adapter durch denselben Prepare-/Reuse-Vertrag. `SpeechRuntimeOptionProjection` bildet Übersetzungs- und Initial-Prompt-Anforderungen anhand der Katalogfähigkeiten auf die effektive ASR-Konfiguration ab; ein Vertragstest prüft jedes katalogisierte Modell. Es fehlt kein allgemeiner Capability- oder Workflow-Framework-Neubau. Der konkrete Rest für #37 ist Modellprovenienz für Nicht-Fluid-Artefakte und eine reale Modellmatrix für Whisper/NeMo, die wegen der lokal fehlenden Laufzeitinstallation noch offen ist. Die Controller-Tests decken Prepare-Coalescing, Generationen und Cancellation/Drain ab.
- Der explizite Streamingstart für dateibasierten Abschluss wird von der Runtime genutzt. Whisper hält dabei maximal 45 Sekunden Live-Audio; NeMo hält für diesen Pfad keinen Live-Audiospeicher. `NemoSpeechEngineTests.testFileBackedStreamingDoesNotRetainCapturedAudio` prüft das mit 70 Sekunden synthetischer Chunks direkt am Engine-Puffer; das ist ein Vertragsnachweis und keine RSS-Messung. Fluid gibt bestätigte Fenster frei und meldet einen Verarbeitungsrückstand über 60 Sekunden als Fehler; diese Grenze betrifft den Rückstand, nicht die Aufnahmedauer. Der bisherige eigenständige Streamingabschluss behält seinen vollständigen In-Memory-Vertrag. Kurze Offline-Modell-Smokes und ein synthetischer 30-Minuten-Dateitest für Fluid bestehen. Für Fluid liegt jetzt zusätzlich eine reproduzierbare Kurzlauf-Baseline mit p95 und XCTest-Prozess-Peak-RSS auf Mac16,12 vor; App-/Mikrofonlast, CPU/Energie und vollständige Hardware-Regression bleiben offen.
- Ein Fehlercallback der Live-ASR beendet nun die aktive Sitzung kontrolliert und lässt den bestätigten Audiojob für Recovery erhalten. Fehler aus Final-ASR und anderen Pipeline-Schritten bleiben an ihren jeweiligen `throws`-Pfaden.
- Finalize und Recovery/Reprocessing verwenden dieselbe finale Textpipeline für Normalisierung, Snippets, optionale finale AI und abschließende Bereinigung. Beide behalten ihren eigenen Snapshot- beziehungsweise Session-Einstieg und ihre jeweilige Zustellungsregel.
- `JobPersistence` legt Jobs und Versuche in SQLite ab, speichert einen geheimnisfreien Verarbeitungssnapshot und schreibt Ergebnisrevision plus erfolgreichen Job-/Versuchsstatus transaktional. Ein Job und sein erster Versuch entstehen gemeinsam. Die von Cortexa verwendeten Checkpoint-Schritte stammen jetzt aus `DictationProcessingCheckpointStage`; die SQLite-Spalte bleibt als String offen für Legacy-/zukünftige Werte, während bekannte Raw-Werte vertraglich getestet sind. Online-Backup/Restore prüft SQLite-Integrität; ein expliziter WAL-Checkpoint ist vorhanden.
- SQLite-Schemaversion 5 ergänzt nullable Felder für das finale ASR-Transkript und die erkannte Sprache. Diese Zwischenwerte werden zusammen mit `asr-complete` atomar gesichert und bei Audio- oder Statusupdates erhalten. Eine erfolgreiche Ergebnisrevision löscht Zwischenstände aller Versuche des Jobs in derselben Transaktion; der Abschluss eines Wiederaufnahmeversuchs entfernt also auch die kopierte Payload des Ursprungsversuchs. Das Upgrade von v4 wird vorab gesichert. Die neuen Persistenz- und Recovery-Tests bestehen.
- Die Finalize-Runtime schreibt Sprache und ASR-Rohtext vor der Textpipeline. Nach Prozessabbruch zeigt Recovery „Textverarbeitung fortsetzen“ an und verarbeitet den gesicherten Checkpoint mit dem ursprünglichen Snapshot weiter, ohne automatisch zuzustellen. Ein echter SIGKILL-Test deckt den Absturz direkt nach dem Checkpoint ab; ein SQLite-End-to-End-Test prüft das text-only Resume und das Löschen aller Zwischenpayloads nach erfolgreichem Ergebnis.
- Zustandswechsel von Job und Versuch erfolgen gemeinsam in einer SQLite-Transaktion. Audio-Checkpoints aktualisieren ausschließlich den bestätigten Offset und dürfen ihn nicht zurücksetzen; sie überschreiben weder Abbruchzustand noch Fehlermeldung eines Versuchs.
- Eine unbekannte neuere SQLite-Schemaversion wird vor der Änderung des Journalmodus abgewiesen. Ein Vertragstest überprüft dabei die unveränderten Datenbankbytes; ein vollständiger Downgradevertrag bleibt offen.
- Vor dem Upgrade einer bestehenden älteren SQLite-Schemaversion wird ein mit SQLite kopierter und auf Integrität geprüfter lokaler Snapshot als eigenständige Datei angelegt. Kann die Sicherung nicht erstellt werden, startet das Upgrade nicht. Da sie den gesamten alten Datenbestand enthalten kann, werden interne Schema-Sicherungen vor einer Joblöschung entfernt.
- Beim Öffnen der aktiven Datenbank prüft `SQLiteDictationJobRepository` jetzt Integrität und Fremdschlüssel, bevor WAL, Migrationssicherung oder Schemaänderungen beginnen. Tests belegen, dass ein verwaister Attempt und eine verletzte `CHECK`-Regel jeweils mit verständlichem Fehler und byte-identischer Quelldatenbank abgewiesen werden. Ein vereinfachter synthetischer Bestand mit je 100.000 Jobs und Versuchen benötigte unter arm64 macOS 27.2.1 / SQLite 3.54.0 68,5 ms für `integrity_check` und 16,5 ms für `foreign_key_check`; echte Nutzerbestände und Konfigurations-Snapshots wurden damit nicht gemessen.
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
- Beim Start werden aktive Jobs als unterbrochen markiert und SQLite-Ergebnisse mit der bestehenden History abgeglichen. Eine Recovery-Sektion zeigt Jobs und ermöglicht manuelles Reprocessing oder Verwerfen. Mit bestätigtem Audio wird ASR erneut ausgeführt, sofern kein gesicherter `asr-complete`-Checkpoint vorliegt und die ursprünglichen Audio-/ASR-Optionen gespeichert sind. Unvollständige historische Snapshots blockieren Audio-ASR-Reprocessing, statt unbekannte Defaults anzunehmen. Ein vorhandener ASR-Checkpoint setzt die finale Textpipeline ohne erneute Spracherkennung fort; ohne Audio kann ein versioniertes gespeichertes Endtranskript weiterhin Snippets und finale Text-AI durchlaufen. Dafür entsteht eine neue Ergebnisrevision mit dem gespeicherten Snapshot und ohne automatische Zustellung. Reine Legacy-History ohne Verarbeitungssnapshot wird nicht als reproduzierbar angeboten.
- Der Startabgleich markiert verwaiste Jobs und Versuche transaktional ohne feste Listenbegrenzung. Die Recovery-Abfrage liest das Audioverzeichnis einmal und aktive Ergebnis-IDs mit einer SQLite-Abfrage, bevor sie unnötige Detailabfragen für abgeschlossene Jobs ohne Audio oder Ergebnis überspringt; für sehr große Bestände fehlt noch eine paginierte Darstellung.
- Ein neues Diktat reserviert die Session, fordert eine laufende Wiederverarbeitung zum Abbruch auf und wartet auf deren Ressourcenfreigabe, bevor es Modell und Aufnahme startet. Die Wiederverarbeitung prüft Cancellation zwischen Konvertierung, ASR, AI und Ergebnisablage; unterbrochene Versuche bleiben nachvollziehbar. Bereits laufende native Inferenz muss ihren sicheren Abbruchpunkt erreichen, bevor das Diktat startet.
- Die bisherige macOS-JSON-History wird über SQLite-Schemaversion 3 einmalig, transaktional und mit stabilen IDs in abgeschlossene Jobs überführt. Bereits in SQLite vorhandene IDs werden als kanonisch behandelt. Ein dauerhafter Importmarker verhindert Wiederholung; die alte JSON-Datei wird erst entfernt, nachdem alle nichtleeren Einträge in der SQLite-Projektion nachgewiesen sind. Anschließend ist SQLite die maßgebliche History; die JSON-Datei wird nicht weiter parallel beschrieben.
- Vor dem Import wird eine lokale, zugriffsgeschützte Kopie der JSON-Quelle angelegt und byteweise überprüft. Bei veränderter Quelle bleibt diese erhalten. Da die Sicherung den gesamten alten Verlauf enthält, werden solche internen Migrationssicherungen vor dem Löschen eines beliebigen Verlaufseintrags entfernt. Solange die alte Quelle noch existiert, wird Löschen mit einem Hinweis verweigert.
- Taucht nach abgeschlossenem Import erneut eine alte JSON-History auf, prüft SQLite jeden nichtleeren Eintrag gegen alle gespeicherten Ergebnisversionen. Neue oder abweichende Einträge stoppen den Import mit einem Hinweis und erhalten die Quelldatei samt Sicherung. Die History zeigt lesbare Einträge beider Quellen; bei gleicher ID zeigt sie vorläufig die alte Variante und bewahrt die SQLite-Version. Ein automatischer Konfliktabgleich oder ein unterstützter Downgrade ist damit noch nicht implementiert.
- Die History liest aktive Ergebnisversionen und zugehörige Versuchsmetadaten über eine gemeinsame SQLite-Abfrage unabhängig von der Anzahl neuerer Jobs. Sie zeigt Ergebnisse auch während oder nach einer unterbrochenen Wiederverarbeitung; zum Löschen markierte Jobs werden nicht angezeigt.
- SQLite-Schemaversion 4 ergänzt einen terminalen Löschzustand. Ausstehende Joblöschungen werden beim App-Start fortgesetzt; Datenbanktrigger verhindern, dass verspätete Versuche oder Ergebnisversionen einen zum Löschen markierten Job wieder aktivieren.
- Der App-Start entfernt jetzt erkannte `.f32`-Journale ohne zugehörigen Job sowie temporäre Finalisierungs-WAVs. Journale bestehender Jobs und unbekannte Dateien bleiben erhalten. Eine laufende Aufnahme oder Wiederverarbeitung blockiert diese Bereinigung.
- `DictationConfigurationSnapshotFactory` baut den gespeicherten, geheimfreien Versuchssnapshot aus expliziten effektiven Einstellungen. Der aus dem fokussierten Feld gelesene Kontext bleibt ausschließlich in der laufenden Diktatsitzung und wird nicht in Jobs persistiert. SQLite-Schema v6 bereinigt entsprechende historische Felder aus vorhandenen Snapshots; Reprocessing läuft ohne alten Feldkontext weiter. Die aktuellen Live-/Finalize-AI-Aufrufe erhalten den Kontext weiterhin direkt aus der Sitzung.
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

Dieses Dokument hält Architekturentscheidungen und den ursprünglichen Befund des Umbaus fest. Der laufende Stand, die Verhaltensmatrix und die tatsächlich ausgeführten Nachweise stehen vorrangig in [architecture-baseline.md](architecture-baseline.md); die folgende Ist-Beschreibung wurde am 2026-12-01 mit dem aktuellen Branch abgeglichen. Der Umbau soll die macOS-App wartbar, performant, lokal-first und nach Abbrüchen verlässlich machen. Er implementiert keine Meeting- oder Wissensfunktionen.

Issue [#28](https://github.com/LeonStadler/Cortexa/issues/28) ist das Umsetzungsfundament. #24 (Dokumentationsbibliothek), #25 (RAG), #26 (MCP/Agenten) und #27 (optionale iCloud-Synchronisierung) bleiben nachgelagert. Issue [#16](https://github.com/LeonStadler/Cortexa/issues/16) ist ein späterer, deutlich größerer Meeting-Anwendungsfall und kein Bestandteil dieses Refactors. #17 darf weiterhin nur Chat-Completion-Provider für Textnachbearbeitung ergänzen.

## Kurzbefund zum aktuellen Stand

Die bestehenden SwiftPM-Grenzen bleiben sinnvoll: `ASRCore`, `FluidASRMac`, `AudioCore`, `SessionCore`, `SnippetCore`, `AIProcessingCore`, `TextTargetMac`, `CapabilityCore` und `JobPersistence` bilden Fähigkeiten und Persistenz ab. Der Quellstand braucht keinen allgemeinen Workflow- oder Agenten-Framework-Neubau.

Die AppShell ist bereits in Controller, Facades, Präsentationsprojektionen und `MacAppPreferencesStore` aufgeteilt; Provider- und Modelländerungen werden an `AIProviderController` delegiert. `MacAppState.swift` bleibt ein großer Composition- und Präsentationszustand. `DictationRuntime.swift` koordiniert weiterhin Session-Policy, Capture, Audiojournal, ASR-Aufrufe und Zustellungssemantik. Die zeitgesteuerte Wiederholung beim fehlenden Live-Textziel liegt jetzt in `PendingStreamingInsertionCoordinator`; ihre konkreten macOS-Zieloperationen bleiben an der Runtime-Grenze. Beide großen Dateien benötigen weitere fachlich begründete Extraktionen, nicht bloß eine Aufteilung in Extensions.

Die Runtime verwendet `SynchronizedSessionState` als synchronisierten Eigentümer der getesteten `TranscriptionSessionStateMachine`. Jobs, Versuche, Einstellungssnapshots, Ergebnisrevisionen und bestätigte Audio-Checkpoints werden über SQLite und separate Audiojournale dauerhaft gehalten. Neustart-Recovery und manuelles Reprocessing sind implementiert. Noch offen sind reale Crash-Injection über alle Datei-/SQLite-Grenzen, vollständige Datenlebenszyklus- und Geräteabnahmen sowie die messbare Performance-Abnahme unter realer Aufnahme.

## Änderungen seit der ersten Aufnahme

Zwischen `4d2d561` und `4dbc918` wurden 31 versionierte Dateien mit 1.002 hinzugefügten und 80 entfernten Zeilen geändert. Die vorherigen lokalen Planungsdateien wurden erhalten.

- PR #35 / Issue #34 ergänzt Phonon-2 und Parakeet Redux über das neue SwiftPM-Ziel `FluidASRMac` und die exakt gebundene Abhängigkeit FluidAudio `0.17.7`.
- Native Core-ML-Bundles besitzen revisionsgebundene Dateimanifeste mit Größen und SHA-256-Prüfung; Modellkatalog, Installation, Entfernung und Sprachkompatibilität wurden erweitert.
- Die Sprachkompatibilitätsregel liegt nun auf `VoiceModelDescriptor` und wird von Modellpolitik, Runtime-Konfigurationsauflösung und Settings-Modellfilterung geteilt; katalogbezogene Tests schützen Auto-, feste und explizit unterstützte Sprachcodes.
- Native Modelle werden vor Aufnahmebeginn geladen und vorgewärmt. Live-Verarbeitung nutzt überlappende Fenster; das finale Transkript verarbeitet weiterhin die gesammelten Samples.
- Die jüngste Änderung beschreibt Live-Einfügung genauer: simulierte Tastatur gilt für finale Zustellung; Live-Patches erfolgen per AX beziehungsweise bestehendem Paste-Pfad.
- Das Paket verwendet nun Swift-Tools 6.2, aber Sprachmodus 5. Das XcodeGen-App-Projekt setzt weiterhin `SWIFT_VERSION: 5.10`. Tools-, SDK-, Sprachmodus- und Deployment-Version sind getrennte Verträge und gemeinsam abzugleichen.

Die neuen Modelle werden als bestehende Produktfunktion geschützt. Architekturarbeit darf ihre Vorbereitung, Sprachwahl, Live-Kadenz, installierten Bundles und Offline-Nutzung nicht zurücksetzen.

## Ist-Architektur

| Bereich | Vorhandener Aufbau | Bewertung |
| --- | --- | --- |
| macOS Oberfläche und App-Zustand | SwiftUI/Menu-Bar-App in `apps/macos/AppShell`; `MacAppState` komponiert Controller, Lifecycle und veröffentlichte UI-Zustände | Controller und Facades kapseln mehrere Fähigkeiten; die große Composition- und Präsentationsdatei bleibt zu verkleinern |
| Laufzeit | `DictationRuntime` verbindet Start/Stop, Sessionzustand, Capture, Audiojournal, ASR und Zustellung; `FinalizeAudioCoordinator`, `DictationReprocessingCoordinator`, `LiveInsertionCoordinator` und weitere Helfer besitzen Teilverantwortungen | Drei feste Live-, Finalize- und Reprocess-Pfade sowie dauerhafte Jobs sind vorhanden; Sessionkoordination und Zustellung bleiben teilweise gekoppelt |
| Fachmodule | SwiftPM-Ziele für ASR, Audio, Session, Snippets, AI-Textverarbeitung, Textziel, Capability-Profiling und SQLite-Persistenz | Gute Basis; weitere Grenzen nur für eigenständige Ownership, Nebenläufigkeit oder nachweisbare Tests einführen |
| Native ASR | `ASRCore` definiert den neutralen Engine-Vertrag; `FluidASRMac` implementiert Phonon-2 und Parakeet Redux über FluidAudio, weitere Engines sind Adapter | Modellvorbereitung und Engine-Lifecycle liegen im `SpeechRecognitionRuntimeController`; reale Modellmatrix und Hardwaremessungen bleiben offen |
| iOS | Host-App und Keyboard-Extension mit App-Group-Sharing | Separater Produktpfad; in diesem Refactor nur Deployment-/Shared-Core-Kompatibilität beachten |
| Konfiguration | `MacAppPreferencesStore` bündelt Präferenzschlüssel und Speicherung; API-Secrets liegen getrennt im Keychain; jeder Job erhält einen geheimnisfreien Konfigurationssnapshot | Präferenzänderungen gelten für neue Jobs; Wiederverarbeitung verwendet den gespeicherten Snapshot und erzeugt eine neue Ergebnisrevision |

Der Produktvertrag setzt macOS 26. XcodeGen-Projekt und SwiftPM-Plattformdefinition setzen dies im aktuellen Stand konsistent um; iOS-Host-App und Keyboard-Extension behalten ihr separates Deployment-Ziel. Gemeinsame Pakete dürfen keine macOS-Framework-Abhängigkeit übernehmen.

## Persistenzvertrag heute

| Daten | Aktueller Speicher / Lebensdauer | Konsequenz |
| --- | --- | --- |
| Einstellungen | `UserDefaults` über `MacAppPreferencesStore`; Provider-/Override-Werte bleiben kompatibel serialisiert | Für jeden neuen Job wird die wirksame, geheimnisfreie Konfiguration versioniert gespeichert; laufende und gespeicherte Versuche ändern sich nicht durch neue Einstellungen |
| API-Schlüssel | macOS Keychain | Richtige Trennung von Secrets und normaler Konfiguration; Job-Snapshots dürfen keine Schlüssel enthalten |
| Jobs, Versuche und Transcript-History | SQLite unter Application Support; versionierte Migrationen, transaktionale Zustandsübergänge und Ergebnisrevisionen; Legacy-JSON wird geprüft und einmalig migriert | SQLite ist die maßgebliche Job-/History-Projektion. Migrationspfade für ältere SQLite-Versionen und beschädigte Bestände brauchen noch umfassendere Abnahme |
| Aufnahmeaudio | separates 16-kHz-Mono-Float32-Journal mit bestätigtem Sample-Checkpoint in der Versuchsmetadatenzeile | Nur bis zum letzten bestätigten Checkpoint gilt Audio als gesichert; Datei und Metadaten werden nicht als gemeinsame atomare Transaktion behandelt |
| Snippets/Wörterbuch | separate lokale JSON-Stores; ihre Verträge werden nicht allein wegen der Jobdatenbank migriert | Diese Speicher bleiben eigenständig und müssen bei Export/Löschung weiterhin explizit geprüft werden |
| Audit-/Debug-Logs | lokale Dateien mit Rotation bzw. Diagnosefunktionen | Kein Job-Ledger; Logs sind keine zuverlässige Quelle für Recovery |
| Sessionzustand | `SynchronizedSessionState` serialisiert Zugriffe auf `TranscriptionSessionStateMachine`; dauerhafte Job-/Versuchszustände liegen in SQLite | Sessionübergänge sind die Runtime-Wahrheit; Zustand und Job-Ledger bleiben getrennte Verträge und müssen an Fehler-/Recovery-Grenzen zusammengehalten werden |
| Retention und Löschung | Audio-Retention kann „nach Verarbeitung“, sieben Tage, 30 Tage oder dauerhaft sein; Joblöschung markiert SQLite-Status und setzt Artefaktbereinigung fort | Joblöschung und Audio-Retention unterscheiden sich; vollständige Fehler-, Export-, Diagnose- und Uninstaller-Abnahme bleibt erforderlich |

History wird aus aktiven SQLite-Ergebnisrevisionen projiziert. Einzelne Löschungen und das Verwerfen eines aktiven Diktats markieren den Job vor der Dateibereinigung als `deleting`; ausstehende Löschungen werden beim nächsten Start fortgesetzt. Dateirechte und atomare Writes schützen Integrität und Dateizugriff, sind aber keine Verschlüsselung im Ruhezustand. Die Prüfung aller Löschpfade, Crash-Grenzen, fehlgeschlagener Dateibereinigung sowie der installierten App-/Uninstaller-Abnahme ist noch nicht abgeschlossen.

## Verarbeitung heute

1. Start löst Modell- und Sprachoptionen auf, speichert einen Job mit Einstellungssnapshot und öffnet das bestätigte Audiojournal, bevor laufende Verarbeitung beginnt.
2. Live-Diktat reicht begrenzte normalisierte Chunks an die Runtime, stabilisiert bestätigten Text und veränderlichen Tail, wendet Snippets und optionale Live-AI an und aktualisiert die laufende Zustellung.
3. Finalize wartet auf Live-ASR und Audio-Drain, verarbeitet das gespeicherte Float32-Audio dateibasiert, normalisiert Text, wendet Snippets und optionale finale Chat Completion an und sichert eine Ergebnisrevision.
4. Erfolgreiche Ergebnisse erscheinen über die SQLite-History-Projektion. Fehler hinterlassen Job-/Versuchsstatus und bestätigte Artefakte für Recovery.
5. Beim Neustart werden verwaiste Jobs als unterbrochen markiert. Nutzer können Audio-ASR oder ab einem gespeicherten ASR-Checkpoint die Textpipeline erneut ausführen; Wiederverarbeitung erzeugt eine neue Ergebnisrevision und stellt nicht automatisch zu.

AI-Verarbeitung ist bereits sinnvoll als optionale Textnachbearbeitung gekapselt. `AIProcessingService` entscheidet, ob sie läuft, und erhält Rohtext-Fallback bei Fehlern. Diese Fähigkeit bleibt auf Chat Completion begrenzt; es gibt keinen Grund, jetzt Embedding-, Tool- oder Agenten-Abstraktionen vorzuziehen.

## Qualität, Performance und Sicherheit im aktuellen Stand

### Wartbarkeit und Verträge

- Die beiden großen Dateien bleiben das wichtigste Review- und Änderungsrisiko (`MacAppState.swift`: 1.402 Zeilen; `DictationRuntime.swift`: 2.169 Zeilen im aktuellen Branch). Die nächsten Extraktionen müssen fachliche Ownership und Fehlerverträge schaffen, nicht nur Dateien verkleinern.
- `MacAppState` verwendet injizierte Controller, Closure-Zugriffe und Laufzeit-Callbacks. Das erleichtert punktuelle Tests, macht aber Zuständigkeit und Fehlerweitergabe über Modulgrenzen schwer sichtbar.
- Sessionzustand liegt im synchronisierten Speicherautomaten; dauerhafte Jobs und Versuche liegen getrennt in SQLite. Recovery verbindet beides beim Neustart, dennoch bleiben weitere Crash-Grenzen und genau-einmalige Zustellsemantik für externe Textfelder durch reale Abnahme zu bestätigen.
- Kritische Job-/Audiofehler werden persistiert oder sichtbar diagnostiziert. Die Fehlerreaktion bei vollem Datenträger, Schreibschutz und abgebrochenem Cleanup muss über die vorhandenen Einzelfalltests hinaus end-to-end geprüft werden.

### Performance

- Vergleichbare lokale ASR-Kurzläufe für Phonon-2 und Parakeet Redux sind dokumentiert, aber sie bilden weder alle Modellfamilien noch die komplette App mit realer Mikrofonlast ab.
- SQLite-Jobabfragen und Audiojournale vermeiden eine JSON-History als Job-Ledger. Die Aufnahmepuffer und Rückstände sind begrenzt; Peak-RAM, p50/p95 und Queue-Rückstand unter repräsentativer Live-/Finalize-Last müssen noch als vollständige App-Baseline gemessen werden.
- Finale und wiederholte ASR nutzen blockweise Verarbeitung aus dem Float32-Audiojournal. Ein 30-Minuten-Lauf mit synthetischem TTS belegt Dauergrenzen für getestete Modelle, aber keine Erkennungsqualität oder Speichergrenzen auf realer Hardware.
- Vor Integrationsabschluss sind gleiche Hardware, Modellrevision und Arbeitslast für Start, ersten Live-Text, Live-Rückstand, Stop bis Ergebnis/Zustellung, Peak-RAM und Modellfreigabe zu messen.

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

### Speicherentscheidung

Beschlossen und umgesetzt ist ein lokales SQLite-Job-Ledger mit separaten Audio-/Artefaktdateien und typisierten Repository-Verträgen. WAL, Checkpoints, Schema-Migrationen, Backup und Wiederherstellung sind implementiert; History-, Job-, Versuchs- und Ergebnisrevisionen teilen einen stabilen Inhalts-/Jobvertrag. Audio wird nicht als Datenbank-BLOB gespeichert. Die offene Abnahme umfasst reale Bestandsdaten, zusätzliche Crash-Punkte und die Fehlerfälle bei nicht verfügbarem oder vollem Datenträger. Ein generisches ORM oder eine Cloud-Synchronisierung gehören nicht zu diesem Umbau.

## Modulgrenzen und verbleibende Trennung

- **AppShell**: SwiftUI, Menüleisten-/Settings-Zustand, Berechtigungspräsentation, Composition Root. Delegiert Aktionen an Use Cases.
- **Dictation orchestration**: `DictationRuntime` komponiert spezialisierte Koordinatoren. Der Start-Pfad delegiert die feste Job-/ASR-/Capture-Reihenfolge nach dem Preflight an `DictationSessionStartCoordinator`; Zustandsübergänge und Target-Binding verbleiben beim synchronen Runtime-Stateowner. Der Stop-Pfad delegiert die feste Audio-/Finaltext-Sequenz (Capture-Drain, finales Audio-ASR, Einfügungsbarrieren, Sessionvalidierung, Request-Aufbau und Finaltext-Use-Case) an `DictationSessionFinalizationCoordinator`. `DictationSessionStopCoordinator` besitzt nach der synchronen Runtime-Admission die Entscheidungen für finale Ablage/Zustellung, verwertbare Ergebnisse, Fehler-/Recovery-Pfade und Cleanup. Die Runtime liefert dafür konkrete Storage-, Delivery-, Status- und Lifecycle-Ports und validiert Zustandsübergänge weiterhin über den bestehenden synchronen Stateowner. Dies sind begrenzte, vertragsgeprüfte Schritte aus #38/#40, keine vollständige Actor- oder Pipeline-Eigentümerschaft. Live-Verarbeitung und weitere Runtime-Verantwortung bleiben außerhalb dieses Stop-Schnitts.
- **Session/Job domain**: `SessionCore` besitzt Zustandsübergänge; `JobPersistence` hält stabile Job-ID, Snapshot, Checkpoints, Migration und Ergebnisrevisionen. Der Abgleich zwischen flüchtigem Sessionautomaten und dauerhaftem Jobzustand bleibt ein wichtiger Integrationsvertrag.
- **Capture/ASR/Transform**: bestehende Audio-, ASR-, Snippet-, Capability- und AI-Module bleiben Fähigkeiten. Sie erhalten konkrete Inputs und geben Artefakte/Ergebnisse zurück.
- **Delivery**: macOS-spezifische Einfügung, Clipboard und Zielauflösung laufen über `TextTargetMac`-Dienste und Runtime-Koordination. Unklarer externer Einfügeausgang darf nach Recovery nicht automatisch wiederholt werden; vollständige manuelle Abnahme steht aus.
- **Persistence**: Job-/Artefakt-Repositories und Migration/Retention/Löschung bestehen. Secrets bleiben bei Keychain-Services; der Providerkatalog bleibt auf Text-Chat-Completion begrenzt.

Die bestehenden Grenzen werden weiter ausgebaut, wenn sie einen konkreten Ownership- oder Lebenszyklusvertrag prüfbar machen. `MacAppState` und `DictationRuntime` bleiben offene Refactor-Ziele; jede Extraktion muss das bestehende Nutzerverhalten bewahren und durch die Verhaltensmatrix abgesichert sein.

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

## Offene technische Baustellen

| Offener Befund im aktuellen Quellstand | Auswirkung / erforderlicher Schnitt | Nachweis vor Abschluss |
| --- | --- | --- |
| AppShell und Runtime bleiben groß (`MacAppState.swift`: 1.402 Zeilen; `DictationRuntime.swift`: 2.169 Zeilen) | Weitere fachliche Koordinatoren und Use-Case-Grenzen herauslösen; gemeinsame Zustände nur bei klarer Ownership verschieben | Integrationsbuild und gesamte Verhaltensmatrix; Änderungen an Laufzeit-/Delivery-Semantik gesondert charakterisieren |
| Datei- und SQLite-Checkpoint sind keine gemeinsame atomare Transaktion | Abbruchpunkte und Reparaturregeln an Journalöffnung, Audiowrite, Metadatencheckpoint, ASR-Checkpoint und Löschung abdecken | Prozess-Crash-Injection vor/nach den Grenzen mit Bestandsdaten und beschädigten Dateien |
| Löschung, Retention, Diagnoseexport und Deinstallation haben getrennte Verantwortlichkeiten | Bestätigen, dass kein aktiver Writer gelöschte Dateien wiederherstellt und keine nicht vorgesehenen Nutzerdaten exportiert werden | Schreibschutz-/Datenträger-voll-Fälle, Retention, Jobverwerfen, Export und Uninstaller-End-to-End |
| Modellmessungen decken lokale synthetische Kurz-/Langläufe ab, aber nicht die komplette App mit realer Mikrofonaufnahme | Speicherhochpunkt und Queue-Rückstand über Modellfamilien und Live-/Finalize-Wege messen; keine stillen Modell-Limits einführen | Repräsentative echte Sprachdaten und Mikrofonläufe auf unterstützter Hardware mit p50/p95/Peak-RAM |
| Delivery aus Recovery sowie Fokuswechsel und unklarer Einfügeausgang brauchen reale Abnahme | Ergebnis sichern, aber nach Recovery keine möglicherweise doppelte externe Einfügung auslösen | Manuelle Matrix mit TextEdit, Notes, VS Code und Browserfeldern, einschließlich Fokuswechsel/Clipboard-Restore/Auto-Send |

Die offenen Punkte und vorhandenen Testverweise werden in [architecture-baseline.md](architecture-baseline.md) konkreter nachgeführt. Die Tabelle belegt keine reproduzierten Datenverluste, Performance-Regressionen oder erfolgreichen Geräteabnahmen, sofern sie dort nicht ausdrücklich mit Messdaten dokumentiert sind.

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
| P3 Modell-Lifecycle ([#37](https://github.com/LeonStadler/Cortexa/issues/37)) | neutrale ASR-Adapter/Factory, Prepare/Prewarm, Ereignisse, Laufzeitbelegung, Download-/Remove-Synchronisation; neue Whisper-/NeMo-Downloads mit gepinnter Quelle und lokalem Provenienzbeleg, ohne Hash-Wiederholung bei jedem Start | alle Modellfamilien starten/stoppen/wechseln/entladen; Cancellation und alte Callbacks verändern keinen neuen Lauf; Revisionen unbekannter Altinstallationen bleiben unbekannt |
| P4 Capture und Scheduling | `AudioCore` als Aufnahmeadapter; sichere Buffer-Ownership, begrenzte Queues, Priorität von Diktat gegenüber Hintergrundarbeit | Adapter ist in die produktive Runtime eingebunden und Vertrags-/Runtime-Tests bestehen; reale Hardware-, Sleep/Wake-, Überlast- und RAM-Messungen fehlen weiterhin |
| P5 Persistenz und Migration ([#39](https://github.com/LeonStadler/Cortexa/issues/39), [#41](https://github.com/LeonStadler/Cortexa/issues/41)) | Job-Repository, Audiojournal, Checkpoints, Schema, Startup-Abgleich, Disk-full und Quarantäne | Prozessabbruch an Schreibgrenzen übersteht Neustart; bestehende History/Settings/Modelle bleiben lesbar; Migration wiederholbar |
| P6 Pipeline-Extraktion ([#40](https://github.com/LeonStadler/Cortexa/issues/40)) | Live/Finalize-Schritte aus Runtime herausziehen, asynchrone Textverarbeitung, Snapshot statt globaler Reads | gleiche Text-/Snippet-/AI-/Delivery-Verträge für alle vorhandenen Kombinationen; keine unbegrenzte AI-Aufrufwarteschlange |
| P7 Recovery und Reprocessing ([#42](https://github.com/LeonStadler/Cortexa/issues/42)) | Jobansicht, unterbrochene Versuche, Retry ab gültiger Stufe, Textnachbearbeitung separat erneut ausführen; AppShell-Recovery-Ablauf liegt im `RecoverableDictationsCoordinator`, während UI-Projektionen in `MacAppState` bleiben | nach Neustart auffindbar; fehlt Audio/Modell/Provider wird konkret erklärt; kein doppeltes Insert/Auto-Send |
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
