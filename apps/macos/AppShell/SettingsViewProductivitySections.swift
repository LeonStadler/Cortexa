import JobPersistence
import SwiftUI

extension SettingsView {
    @ViewBuilder
    var startStopShortcutContent: some View {
        if matches(["shortcut", "kurzbefehl", "hold", "dictation", "diktat"]) {
            Toggle(
                text("Start/Stopp-Kurzbefehl aktiv", "Enable start/stop shortcut"),
                isOn: $appState.toggleShortcutEnabled)

            LabeledContent(text("Kurzbefehl", "Shortcut")) {
                HotkeyRecorderField(
                    hotkey: $appState.selectedHotkey,
                    label: text("Diktier-Kurzbefehl", "Dictation shortcut"),
                    language: effectiveLanguage
                )
                .frame(width: 260)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if let advisory = appState.hotkeyAdvisory {
                HotkeyAdvisoryBox(advisory: advisory)
            }
        }
    }

    @ViewBuilder
    var holdShortcutContent: some View {
        if matches(["shortcut", "kurzbefehl", "hold", "dictation", "diktat"]) {
            Toggle(
                text("Halten-zum-Diktieren aktiv", "Enable hold-to-dictate"),
                isOn: $appState.holdToDictateEnabled)

            LabeledContent {
                HotkeyRecorderField(
                    hotkey: $appState.holdShortcut,
                    label: text("Halten-zum-Diktieren-Kurzbefehl", "Hold-to-dictate shortcut"),
                    language: effectiveLanguage
                )
                .frame(width: 260)
                .frame(maxWidth: .infinity, alignment: .trailing)
            } label: {
                SettingsFieldLabel(
                    title: text("Hold-Kurzbefehl", "Hold shortcut"),
                    helpText: text(
                        "Fn allein wird im aktuellen globalen Hotkey-Pfad nicht zuverlässig unterstützt.",
                        "Fn by itself is not supported reliably in the current global hotkey path."
                    )
                )
            }
            .disabled(!appState.holdToDictateEnabled)

            if appState.holdToDictateEnabled, let advisory = appState.holdShortcutAdvisory {
                HotkeyAdvisoryBox(advisory: advisory)
            }
        }
    }

    @ViewBuilder
    var cancelShortcutContent: some View {
        if matches(["shortcut", "kurzbefehl", "cancel", "abbrechen", "diktat"]) {
            Toggle(
                text("Abbrechen-Shortcut aktiv", "Enable cancel shortcut"),
                isOn: $appState.cancelShortcutEnabled)

            LabeledContent(text("Abbrechen-Kurzbefehl", "Cancel shortcut")) {
                HotkeyRecorderField(
                    hotkey: $appState.cancelShortcut,
                    label: text("Abbrechen-Kurzbefehl", "Cancel shortcut"),
                    language: effectiveLanguage
                )
                .frame(width: 260)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .disabled(!appState.cancelShortcutEnabled)

            if appState.cancelShortcutEnabled, let advisory = appState.cancelShortcutAdvisory {
                HotkeyAdvisoryBox(advisory: advisory)
            }
        }
    }

    @ViewBuilder
    var modeSwitchShortcutContent: some View {
        if matches(["shortcut", "kurzbefehl", "mode", "modus", "diktat"]) {
            Toggle(
                text("Moduswechsel-Shortcut aktiv", "Enable mode switch shortcut"),
                isOn: $appState.modeSwitchShortcutEnabled)

            LabeledContent(text("Moduswechsel-Kurzbefehl", "Mode switch shortcut")) {
                HotkeyRecorderField(
                    hotkey: $appState.modeSwitchShortcut,
                    label: text("Moduswechsel-Kurzbefehl", "Mode switch shortcut"),
                    language: effectiveLanguage
                )
                .frame(width: 260)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .disabled(!appState.modeSwitchShortcutEnabled)

            if appState.modeSwitchShortcutEnabled,
                let advisory = appState.modeSwitchShortcutAdvisory
            {
                HotkeyAdvisoryBox(advisory: advisory)
            }
        }
    }

    @ViewBuilder
    var historyActionContent: some View {
        if historyHasMatches {
            HStack(alignment: .center, spacing: 10) {
                Button(text("Letztes Diktat kopieren", "Copy last dictation")) {
                    copyToClipboard(appState.latestDictationText)
                }
                .liquidGlassPrimaryButtonStyle()
                .disabled(appState.latestDictationText.isEmpty)

                Button(text("Verlauf exportieren", "Export history")) {
                    appState.exportHistoryAsText()
                }
                .liquidGlassSecondaryButtonStyle()

                Button(role: .destructive) {
                    appState.clearHistory()
                } label: {
                    Text(text("Verlauf leeren", "Clear history"))
                }
                .liquidGlassDestructiveButtonStyle()
            }
        }
    }

    @ViewBuilder
    var historyRetentionContent: some View {
        if historyHasMatches {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent {
                    Picker(
                        text("Verlauf aufbewahren", "Keep history"),
                        selection: $appState.historyRetentionPolicy
                    ) {
                        ForEach(HistoryRetentionPolicy.allCases) { policy in
                            Text(
                                policy.localizedDisplayName(
                                    interfaceLanguageCode: effectiveLanguage.embeddedInterfaceCode)
                            ).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .settingsFormMenuPickerSlot(minWidth: 180)
                } label: {
                    SettingsFieldLabel(
                        title: text("Verlauf aufbewahren", "Keep history"),
                        helpText: text(
                            "Legt fest, wie lange fertige Transkripte in der lokalen History bleiben.",
                            "Controls how long completed transcripts remain in the local history."
                        )
                    )
                }

                LabeledContent {
                    Picker(
                        text("Audio nach Verarbeitung", "Audio after processing"),
                        selection: $appState.audioRetentionPolicy
                    ) {
                        ForEach(AudioRetentionPolicy.allCases) { policy in
                            Text(
                                policy.localizedDisplayName(
                                    interfaceLanguageCode: effectiveLanguage.embeddedInterfaceCode)
                            ).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .settingsFormMenuPickerSlot(minWidth: 180)
                } label: {
                    SettingsFieldLabel(
                        title: text("Audio nach Verarbeitung", "Audio after processing"),
                        helpText: text(
                            "Steuert nur Audio erfolgreicher Diktate. Unterbrochene oder fehlgeschlagene Aufnahmen bleiben bis zur Verarbeitung oder zum Verwerfen erhalten.",
                            "Applies only to successfully processed dictations. Interrupted or failed recordings remain until processed or discarded."
                        )
                    )
                }
            }
        }
    }

    @ViewBuilder
    var recoverableDictationsContent: some View {
        if let loadError = appState.recoverableDictationsLoadError {
            Label(
                text(
                    "Wiederherstellbare Diktate konnten nicht geladen werden: \(loadError)",
                    "Could not load dictations for recovery: \(loadError)"
                ),
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
            .textSelection(.enabled)
        }

        if appState.recoverableDictations.isEmpty {
            Text(
                appState.recoverableDictationsLoadError == nil
                    ? text("Keine unterbrochenen Diktate.", "No interrupted dictations.")
                    : text("Der gespeicherte Wiederherstellungsstatus ist nicht verfügbar.", "The saved recovery status is unavailable.")
            )
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(
                    text(
                        "Gesicherte Aufnahmen bleiben lokal und werden erst nach deiner Aktion erneut verarbeitet.",
                        "Saved recordings remain local and are reprocessed only after you choose an action."
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)

                ForEach(appState.recoverableDictations) { dictation in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(formattedHistoryDate(dictation.createdAt))
                                .font(.headline)
                            Text("\(dictation.modelID) · \(dictation.languageCode) · \(dictation.state.rawValue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let failureMessage = dictation.failureMessage {
                                Text(failureMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if dictation.canResumeTextProcessing {
                                Text(
                                    text(
                                        dictation.hasConfirmedAudio
                                            ? "Die Spracherkennung ist bereits gesichert. Die Textverarbeitung wird mit den gespeicherten Einstellungen fortgesetzt."
                                            : "Audio wurde aufbewahrungsgemäß entfernt. Die gesicherte Spracherkennung kann mit den gespeicherten Einstellungen fortgesetzt werden.",
                                        dictation.hasConfirmedAudio
                                            ? "Recognition is already saved. Text processing will resume with the saved settings."
                                            : "Audio was removed according to retention. The saved recognition can resume with its original settings."
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            } else if let reason = dictation.audioReprocessingUnavailableReason {
                                Text(
                                    audioReprocessingUnavailableMessage(
                                        reason,
                                        canReprocessText: dictation.canReprocessText)
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            } else if !dictation.hasConfirmedAudio {
                                Text(
                                    text(
                                        dictation.canReprocessText
                                            ? "Audio wurde aufbewahrungsgemäß entfernt. Das gespeicherte Transkript kann weiterhin mit Snippets und Text-AI nachbearbeitet werden."
                                            : "Kein bestätigtes Audio oder gespeichertes Transkript verfügbar.",
                                        dictation.canReprocessText
                                            ? "Audio was removed according to retention. The saved transcript can still be processed with snippets and text AI."
                                            : "No confirmed audio or saved transcript is available."
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        Button {
                            appState.reprocessDictation(dictation.id)
                        } label: {
                            if appState.reprocessingDictationID == dictation.id {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text(
                                    dictation.canResumeTextProcessing
                                        ? text("Textverarbeitung fortsetzen", "Resume text processing")
                                        : (dictation.canReprocessAudio
                                            ? text("Erneut transkribieren", "Transcribe again")
                                            : (dictation.canReprocessText
                                                ? text("Text nachbearbeiten", "Reprocess text")
                                                    : audioReprocessingUnavailableTitle(
                                                        dictation.audioReprocessingUnavailableReason)))
                                )
                            }
                        }
                        .disabled(
                            !(dictation.canReprocessAudio || dictation.canResumeTextProcessing || dictation.canReprocessText)
                                || appState.reprocessingDictationID != nil)

                        if dictation.canReprocessText {
                            Button {
                                appState.copyRecoverableDictationTranscript(dictation.id)
                            } label: {
                                Text(text("Text kopieren", "Copy text"))
                            }
                            .disabled(appState.reprocessingDictationID == dictation.id)
                            .accessibilityLabel(text("Gesichertes Transkript kopieren", "Copy saved transcript"))
                        }

                        Button(role: .destructive) {
                            appState.discardRecoverableDictation(dictation.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .disabled(appState.reprocessingDictationID == dictation.id)
                        .accessibilityLabel(text("Diktat verwerfen", "Discard dictation"))
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder
    var historyEntriesContent: some View {
        TextField(text("Verlauf durchsuchen", "Search history"), text: $historySearchText)
            .onChange(of: historySearchText) { _, value in appState.searchTranscriptHistory(value) }
        if filteredHistory.isEmpty {
            Text(text("Keine Transkripte gefunden.", "No transcripts found."))
                .foregroundStyle(.secondary)
        } else {
            Table(compactHistoryEntries) {
                TableColumn(text("Datum", "Date")) { entry in
                    Text(formattedHistoryDate(entry.createdAt))
                        .textSelection(.enabled)
                }
                .width(min: 118, ideal: 140)
                TableColumn(text("Modus", "Mode")) { entry in
                    Text("[\(entry.mode) • \(entry.languageCode)]")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .width(min: 100, ideal: 120)
                TableColumn(text("Zustellung", "Delivery")) { entry in
                    Text(deliveryStatusLabel(entry.deliveryStatus))
                        .help(entry.deliveryFailureDetail ?? deliveryStatusLabel(entry.deliveryStatus))
                        .foregroundStyle(entry.deliveryStatus == .failed ? .orange : .secondary)
                        .font(.caption)
                }
                .width(min: 105, ideal: 120)
                TableColumn(text("Vorschau", "Preview")) { entry in
                    Text(entry.text)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                }
                TableColumn("") { entry in
                    HStack(spacing: 6) {
                        HistoryVersionsButton(appState: appState, jobID: entry.id, language: effectiveLanguage)
                        Button {
                            appState.copyHistoryEntry(entry)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(
                            text("Diktat kopieren", "Copy dictation")
                        )
                        Button(role: .destructive) {
                            appState.removeHistoryEntry(entry.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(
                            text("Diktat löschen: ", "Delete dictation: ")
                                + formattedHistoryDate(entry.createdAt))
                    }
                }
                .width(ideal: 72)
            }
            .frame(minHeight: 200)

            Button(text("Weitere Diktate laden", "Load more dictations")) {
                appState.loadMoreTranscriptHistory()
            }
            .disabled(!appState.canLoadMoreTranscriptHistory)

            if !isSearching, filteredHistory.count > compactHistoryEntries.count {
                Text(
                    text(
                        "Es werden zuerst die letzten \(compactHistoryEntries.count) Diktate angezeigt. Über die Suche findest du ältere Einträge.",
                        "The latest \(compactHistoryEntries.count) dictations are shown first. Use search to find older entries."
                    )
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    func deliveryStatusLabel(_ status: DictationDeliveryStatus) -> String {
        switch status {
        case .unknown, .pending:
            return text("Ausgang unklar", "Outcome unclear")
        case .notRequested:
            return text("Nur Verlauf", "History only")
        case .inserted:
            return text("Eingefügt", "Inserted")
        case .copiedToClipboard:
            return text("Kopiert", "Copied")
        case .failed:
            return text("Fehlgeschlagen", "Failed")
        }
    }

    func audioReprocessingUnavailableTitle(
        _ reason: AudioReprocessingUnavailableReason?
    ) -> String {
        guard let reason else {
            return text("Einstellungen fehlen", "Settings unavailable")
        }
        switch reason {
        case .missingASRConfiguration:
            return text("Einstellungen fehlen", "Settings unavailable")
        case .modelNotInCatalog, .modelArtifactMissing, .modelArtifactResolutionFailed:
            return text("Modell nicht verfügbar", "Model unavailable")
        }
    }

    func audioReprocessingUnavailableMessage(
        _ reason: AudioReprocessingUnavailableReason,
        canReprocessText: Bool
    ) -> String {
        switch reason {
        case .missingASRConfiguration:
            return text(
                canReprocessText
                    ? "Die ursprünglichen Audio-/ASR-Einstellungen fehlen. Audio wird nicht erneut transkribiert; das gesicherte Transkript kann textverarbeitet werden."
                    : "Die ursprünglichen Audio-/ASR-Einstellungen fehlen. Die gesicherte Aufnahme kann nicht sicher erneut transkribiert werden.",
                canReprocessText
                    ? "The original audio/ASR settings are missing. Audio will not be transcribed again; the saved transcript can still be reprocessed."
                    : "The original audio/ASR settings are missing. The saved recording cannot be safely transcribed again.")
        case .modelNotInCatalog(let modelID):
            return text(
                canReprocessText
                    ? "Das gespeicherte Sprachmodell \(modelID) ist nicht verfügbar. Audio kann nicht erneut transkribiert werden; das gesicherte Transkript kann textverarbeitet werden."
                    : "Das gespeicherte Sprachmodell \(modelID) ist nicht verfügbar. Audio kann nicht erneut transkribiert werden.",
                canReprocessText
                    ? "The saved speech model \(modelID) is unavailable. Audio cannot be transcribed again; the saved transcript can still be reprocessed."
                    : "The saved speech model \(modelID) is unavailable. Audio cannot be transcribed again.")
        case .modelArtifactMissing(let modelID):
            return text(
                canReprocessText
                    ? "Die Modelldatei für \(modelID) fehlt. Audio kann nicht erneut transkribiert werden; das gesicherte Transkript kann textverarbeitet werden."
                    : "Die Modelldatei für \(modelID) fehlt. Audio kann nicht erneut transkribiert werden.",
                canReprocessText
                    ? "The model file for \(modelID) is missing. Audio cannot be transcribed again; the saved transcript can still be reprocessed."
                    : "The model file for \(modelID) is missing. Audio cannot be transcribed again.")
        case .modelArtifactResolutionFailed(let modelID, let detail):
            return text(
                canReprocessText
                    ? "Das Sprachmodell \(modelID) kann nicht verwendet werden: \(detail) Das gesicherte Transkript kann weiterhin textverarbeitet werden."
                    : "Das Sprachmodell \(modelID) kann nicht verwendet werden: \(detail)",
                canReprocessText
                    ? "The speech model \(modelID) cannot be used: \(detail) The saved transcript can still be reprocessed."
                    : "The speech model \(modelID) cannot be used: \(detail)")
        }
    }

    @ViewBuilder
    var snippetNewEntryRows: some View {
        if matches(["snippet", "textbaustein", "replacement", "trigger"]) {
            LabeledContent(text("Trigger", "Trigger")) {
                TextField(text("Trigger", "Trigger"), text: $newSnippetTrigger)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 200)
                    .accessibilityLabel(text("Snippet-Trigger", "Snippet trigger"))
                    .onSubmit { commitNewSnippet() }
            }
            LabeledContent(text("Ersetzung", "Replacement")) {
                TextField(
                    text("Ersetzung", "Replacement"),
                    text: $newSnippetReplacement,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .lineLimit(3, reservesSpace: true)
                .accessibilityLabel(text("Snippet-Ersetzung", "Snippet replacement"))
                .onSubmit { commitNewSnippet() }
            }
            if newSnippetTriggerIsDuplicate, !trimmedNewSnippetTrigger.isEmpty {
                Text(
                    text("Dieser Trigger ist bereits vergeben.", "This trigger is already in use.")
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Button(text("Hinzufügen", "Add")) {
                commitNewSnippet()
            }
            .liquidGlassPrimaryButtonStyle()
            .disabled(!canCommitNewSnippet)
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    var snippetImportExportRows: some View {
        if matches([
            "snippet", "textbaustein", "replacement", "trigger", "json", "import", "export",
            "importieren", "exportieren",
        ]) {
            HStack(alignment: .center, spacing: 10) {
                Button(text("JSON importieren", "Import JSON")) {
                    appState.importSnippetsFromJSON()
                }
                .liquidGlassSecondaryButtonStyle()
                Button(text("JSON exportieren", "Export JSON")) {
                    appState.exportSnippetsToJSON()
                }
                .liquidGlassSecondaryButtonStyle()
            }
        }
    }

    @ViewBuilder
    var snippetSavedRows: some View {
        if matches(["snippet", "textbaustein", "replacement", "trigger"])
            || !filteredSnippets.isEmpty
        {
            if filteredSnippets.isEmpty {
                Text(text("Keine Snippets gespeichert.", "No snippets saved."))
                    .foregroundStyle(.secondary)
            } else {
                Table(filteredSnippets) {
                    TableColumn(text("Trigger", "Trigger")) { rule in
                        Text(rule.trigger)
                            .textSelection(.enabled)
                    }
                    TableColumn(text("Ersetzung", "Replacement")) { rule in
                        Text(rule.replacement)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    TableColumn("") { rule in
                        Button(role: .destructive) {
                            appState.removeSnippet(ruleID: rule.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(
                            text("Snippet löschen: ", "Delete snippet: ") + rule.trigger)
                    }
                    .width(ideal: 44)
                }
                .frame(minHeight: 200)
            }
        }
    }

    @ViewBuilder
    var dictionaryNewEntryRows: some View {
        if matches(["dictionary", "wörterbuch", "woerterbuch", "term", "jargon", "namen"]) {
            Toggle(isOn: $appState.dictionaryAutoAddEnabled) {
                SettingsFieldLabel(
                    title: text(
                        "Vorschläge automatisch sammeln",
                        "Collect suggestions automatically"
                    ),
                    helpText: text(
                        "Auffällige Namen und Fachbegriffe werden nach dem finalen Diktat in eine Review-Liste gelegt, statt direkt übernommen zu werden.",
                        "Notable names and jargon are queued for review after final dictation instead of being added blindly."
                    )
                )
            }

            LabeledContent(text("Begriff", "Term")) {
                TextField(text("Begriff", "Term"), text: $newDictionaryTerm)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 220)
                    .onSubmit { commitNewDictionaryTerm() }
            }

            LabeledContent(text("Kategorie", "Category")) {
                Picker(text("Kategorie", "Category"), selection: $newDictionaryCategory) {
                    ForEach(DictionaryTermCategory.allCases) { category in
                        Text(
                            category.localizedDisplayName(
                                interfaceLanguageCode: effectiveLanguage.embeddedInterfaceCode
                            )
                        )
                        .tag(category)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .settingsFormMenuPickerSlot(minWidth: 220)
            }

            LabeledContent(text("Sprachcode", "Language code")) {
                TextField(text("Optional", "Optional"), text: $newDictionaryLanguageCode)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 120)
            }

            HStack(spacing: 10) {
                Button(text("Hinzufügen", "Add")) {
                    commitNewDictionaryTerm()
                }
                .liquidGlassPrimaryButtonStyle()
                .disabled(!canCommitNewDictionaryTerm)
            }
        }
    }

    @ViewBuilder
    var dictionaryToolbarActions: some View {
        HStack(spacing: 8) {
            Button {
                appState.importDictionaryFromJSON()
            } label: {
                Label(text("JSON importieren", "Import JSON"), systemImage: "square.and.arrow.down")
            }
            .help(text("Dictionary als JSON importieren", "Import dictionary as JSON"))

            Button {
                appState.exportDictionaryToJSON()
            } label: {
                Label(text("JSON exportieren", "Export JSON"), systemImage: "square.and.arrow.up")
            }
            .help(text("Dictionary als JSON exportieren", "Export dictionary as JSON"))
        }
        .labelStyle(.iconOnly)
    }

    @ViewBuilder
    var dictionaryReviewQueueRows: some View {
        if matches(["dictionary", "review", "queue", "vorschlag", "suggestion"])
            || !filteredDictionaryReviewQueue.isEmpty
        {
            if filteredDictionaryReviewQueue.isEmpty {
                Text(text("Keine offenen Vorschläge.", "No pending suggestions."))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredDictionaryReviewQueue) { candidate in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(candidate.proposedTerm)
                            Text(
                                candidate.category.localizedDisplayName(
                                    interfaceLanguageCode: effectiveLanguage.embeddedInterfaceCode
                                )
                                    + (candidate.languageCode.map { " • \($0)" } ?? "")
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(text("Übernehmen", "Approve")) {
                            appState.approveDictionaryCandidate(candidate.id)
                        }
                        .liquidGlassPrimaryButtonStyle()
                        Button(role: .destructive) {
                            appState.rejectDictionaryCandidate(candidate.id)
                        } label: {
                            Text(text("Ablehnen", "Reject"))
                        }
                        .liquidGlassDestructiveButtonStyle()
                    }
                }
            }
        }
    }

    @ViewBuilder
    var dictionarySavedRows: some View {
        if matches(["dictionary", "wörterbuch", "woerterbuch", "term", "begriffe"])
            || !filteredDictionaryTerms.isEmpty
        {
            if filteredDictionaryTerms.isEmpty {
                Text(text("Keine Dictionary-Begriffe gespeichert.", "No dictionary terms saved."))
                    .foregroundStyle(.secondary)
            } else if let editingTerm = filteredDictionaryTerms.first(where: {
                $0.id == editingDictionaryTermID
            }) {
                dictionaryTermEditor(for: editingTerm)
            } else {
                Table(filteredDictionaryTerms) {
                    TableColumn(text("Begriff", "Term")) { term in
                        Text(term.term).textSelection(.enabled)
                    }
                    TableColumn(text("Kategorie", "Category")) { term in
                        Text(
                            term.category.localizedDisplayName(
                                interfaceLanguageCode: effectiveLanguage.embeddedInterfaceCode
                            )
                        )
                        .foregroundStyle(.secondary)
                    }
                    TableColumn(text("Quelle", "Source")) { term in
                        Text(term.source == .manual ? text("Manuell", "Manual") : text("Auto", "Auto"))
                            .foregroundStyle(.secondary)
                    }
                    TableColumn("") { term in
                        Button(role: .destructive) {
                            appState.removeDictionaryTerm(termID: term.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(text("Begriff löschen", "Delete term"))
                    }
                    .width(ideal: 44)
                    TableColumn("") { term in
                        Button {
                            beginEditingDictionaryTerm(term)
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(text("Begriff bearbeiten", "Edit term"))
                    }
                    .width(ideal: 44)
                }
                .frame(minHeight: 200)
            }
        }
    }

    @ViewBuilder
    private func dictionaryTermEditor(for term: DictionaryTerm) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("Begriff bearbeiten", "Edit term"))
                .font(.headline)

            LabeledContent(text("Begriff", "Term")) {
                TextField(text("Begriff", "Term"), text: $editingDictionaryTerm)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 220)
                    .onSubmit { commitEditingDictionaryTerm() }
            }

            LabeledContent(text("Kategorie", "Category")) {
                Picker(text("Kategorie", "Category"), selection: $editingDictionaryCategory) {
                    ForEach(DictionaryTermCategory.allCases) { category in
                        Text(
                            category.localizedDisplayName(
                                interfaceLanguageCode: effectiveLanguage.embeddedInterfaceCode
                            )
                        )
                        .tag(category)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .settingsFormMenuPickerSlot(minWidth: 220)
            }

            LabeledContent(text("Sprachcode", "Language code")) {
                TextField(text("Optional", "Optional"), text: $editingDictionaryLanguageCode)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 120)
                    .onSubmit { commitEditingDictionaryTerm() }
            }

            HStack(spacing: 10) {
                Button(text("Speichern", "Save")) {
                    commitEditingDictionaryTerm()
                }
                .liquidGlassPrimaryButtonStyle()
                .disabled(!canCommitEditingDictionaryTerm)

                Button(text("Abbrechen", "Cancel")) {
                    cancelEditingDictionaryTerm()
                }
                .liquidGlassSecondaryButtonStyle()
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .onAppear {
            if editingDictionaryTermID == term.id && editingDictionaryTerm.isEmpty {
                beginEditingDictionaryTerm(term)
            }
        }
    }

}

private struct HistoryVersionsButton: View {
    @ObservedObject var appState: MacAppState
    let jobID: UUID
    let language: AppLanguage
    @State private var showing = false
    @State private var revisions: [DictationResultRevision] = []
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        Button { showing = true } label: { Image(systemName: "clock.arrow.circlepath") }
            .buttonStyle(.borderless)
            .accessibilityLabel(language.text("Versionen vergleichen", "Compare versions"))
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(language.text("Ergebnisversionen", "Result versions")).font(.headline)
                    if let error { Text(error).foregroundStyle(.red) }
                    if isWorking { ProgressView() }
                    ScrollView {
                        ForEach(revisions, id: \.id) { revision in
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Version \(revision.version)" + (revision.isActive ? " ✓" : ""))
                                    .font(.subheadline.bold())
                                Text(revision.transcript).textSelection(.enabled)
                                if !revision.isActive {
                                    Button(language.text("Version übernehmen", "Use version")) {
                                        Task { await activate(revisionID: revision.id) }
                                    }.disabled(isWorking)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                        }
                    }.frame(maxHeight: 420)
                }.padding().frame(width: 440).task { await reload() }
            }
    }

    private func reload() async {
        isWorking = true
        defer { isWorking = false }
        do { revisions = try await appState.resultRevisions(for: jobID); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func activate(revisionID: UUID) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await appState.activateResultRevision(jobID: jobID, revisionID: revisionID)
            revisions = try await appState.resultRevisions(for: jobID)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
