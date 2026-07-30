import SwiftUI
import SwiftData

struct SettingsView: View {
    let pollingService: PollingService
    @AppStorage("pollingInterval") private var pollingInterval = AppConstants.defaultPollingIntervalMinutes
    @Environment(\.modelContext) private var modelContext
    @Environment(\.controlActiveState) private var controlActiveState
    @Query(sort: \DailyUsage.date) private var allUsage: [DailyUsage]
    @State private var showDeleteConfirmation = false
    @State private var reingestComplete = false
    @State private var dataError: String?
    @State private var loginItemState = LoginItemService.state
    @State private var loginItemError: String?

    private var storedRange: String? {
        guard let first = allUsage.first?.date, let last = allUsage.last?.date else { return nil }
        return "\(allUsage.count) days, \(first) to \(last)"
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItemState.isRegistered },
                    set: { setLaunchAtLogin($0) }
                ))
                Text("Claude Code deletes its own session logs after about a month, so a day the app never runs for is lost for good. Starting at login is what stops that gap opening.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let advice = loginItemState.advice {
                    Label(advice, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                }

                if loginItemState == .requiresApproval {
                    Button("Open Login Items") { LoginItemService.openSystemSettings() }
                }

                if let loginItemError {
                    Label(loginItemError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }

            Section("Polling") {
                Stepper("Interval: \(pollingInterval) min", value: $pollingInterval, in: 1...60)
                Text("How often to refresh usage data from local Claude logs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Data") {
                if let storedRange {
                    LabeledContent("Stored history", value: storedRange)
                        .font(.callout)
                }

                HStack {
                    VStack(alignment: .leading) {
                        Text("Re-read Claude Logs")
                        Text("Clears the ingest position and re-scans every log file. Stored day totals are kept and only raised, never lowered. Safe — fixes most wrong-looking numbers.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Re-read") { reingest() }
                        .disabled(pollingService.isPolling)
                }

                HStack {
                    VStack(alignment: .leading) {
                        Text("Delete All History")
                        // The old copy here called this a cache and said fresh data would be
                        // fetched on the next poll. Both were false, and the button sat one click
                        // away from destroying the only copy of months of usage.
                        Text("Permanently deletes every stored day. Claude Code deletes its own logs after about a month, so days older than that CANNOT be re-read and are gone for good.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Delete...", role: .destructive) {
                        showDeleteConfirmation = true
                    }
                }
            }

            if let dataError {
                Section {
                    Label(dataError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        // Form is backed by a scroll view, which does not report its content height as an ideal
        // size — so the window will not grow to fit, it will just scroll. That means this minimum
        // has to cover the *tallest* the form ever gets, including the rows that only appear
        // sometimes (login-item advice, the approval button, either error label). The width does
        // as much work as the height here: the explanatory captions are what wrap, and at 460pt
        // each of them ran to three lines. Measured by SettingsLayoutTests, which fails if the
        // content ever grows past the room this leaves it.
        .frame(
            minWidth: AppConstants.settingsWindowWidth,
            idealWidth: AppConstants.settingsWindowWidth,
            minHeight: AppConstants.settingsWindowMinHeight
        )
        .onChange(of: pollingInterval) { _, newValue in
            pollingService.updateInterval(newValue)
        }
        // The registration lives in the system, not here, so re-read it whenever this window
        // regains focus — the user may have just granted approval or revoked it in System Settings.
        .onChange(of: controlActiveState) { _, _ in
            loginItemState = LoginItemService.state
        }
        .confirmationDialog(
            "Delete all usage history?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete \(allUsage.count) days permanently", role: .destructive) {
                deleteAllHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteWarning)
        }
        .alert("Re-reading logs", isPresented: $reingestComplete) {
            Button("OK") {
                Task { await pollingService.pollNow() }
            }
        } message: {
            Text("Ingest position cleared. Every log file will be re-scanned on the next poll; existing day totals are preserved.")
        }
    }

    /// Applies the toggle through `SMAppService`, then re-reads what the system actually reports.
    ///
    /// The resulting state is never inferred from the requested value: a `register()` that returns
    /// without error can still leave the item at `requiresApproval`, and showing that as plain "on"
    /// would promise a launch that never happens.
    private func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            if enabled {
                try LoginItemService.register()
            } else {
                try LoginItemService.unregister()
            }
        } catch {
            let action = enabled ? "enable" : "disable"
            loginItemError = "Could not \(action) launch at login: \(error.localizedDescription)"
        }
        loginItemState = LoginItemService.state
    }

    private var deleteWarning: String {
        let range = storedRange ?? "no days"
        return """
        This deletes \(range) and cannot be undone.

        Claude Code removes its session logs after roughly a month, so only the most recent weeks \
        could ever be rebuilt. Everything older exists only here. Export first if you might want it.
        """
    }

    /// Clears only ingest bookkeeping so the next poll re-scans every log from the start.
    ///
    /// This is the safe half of what the old single "Reset Database" button did. Cursors and dedup
    /// keys are pure derived state — the logs regenerate them — whereas the day rows they used to
    /// be deleted alongside are not derivable once Claude Code has cleaned up the transcripts.
    private func reingest() {
        dataError = nil
        do {
            try modelContext.delete(model: ParsedFileCursor.self)
            try modelContext.delete(model: SeenMessageKey.self)
            try modelContext.save()
            reingestComplete = true
        } catch {
            dataError = "Could not clear ingest state: \(error.localizedDescription)"
        }
    }

    private func deleteAllHistory() {
        dataError = nil
        do {
            try modelContext.delete(model: SessionUsage.self)
            try modelContext.delete(model: ModelUsage.self)
            try modelContext.delete(model: HourlyUsage.self)
            try modelContext.delete(model: DailyUsage.self)
            try modelContext.delete(model: ParsedFileCursor.self)
            try modelContext.delete(model: SeenMessageKey.self)
            try modelContext.save()
        } catch {
            dataError = "Delete failed, store may be partially cleared: \(error.localizedDescription)"
        }
    }
}
