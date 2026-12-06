import SwiftUI
import SwiftData

enum SidebarItem: Hashable {
    case overview
    case day(String)
}

struct DetailWindowView: View {
    let pollingService: PollingService
    @Query(sort: \DailyUsage.date, order: .reverse) private var allUsage: [DailyUsage]
    @State private var selectedItem: SidebarItem? = .overview
    @AppStorage(AppConstants.asIfModelKey) private var reference = AppConstants.defaultAsIfModel

    var body: some View {
        NavigationSplitView {
            DayPickerView(allUsage: allUsage, selectedItem: $selectedItem)
        } detail: {
            switch selectedItem {
            case .overview:
                OverviewView(allUsage: allUsage, selectedItem: $selectedItem)
            case .day(let date):
                if let selected = allUsage.first(where: { $0.date == date }) {
                    DayDetailView(usage: selected)
                } else {
                    ContentUnavailableView(
                        "No Data",
                        systemImage: "calendar",
                        description: Text("No usage data for this date.")
                    )
                }
            case nil:
                ContentUnavailableView(
                    "Select a Day",
                    systemImage: "calendar",
                    description: Text("Choose a date from the sidebar to view usage details.")
                )
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                // Here rather than in Settings, beside the estimates it changes; Settings has no
                // height left to give (SettingsLayoutTests).
                Picker("Local as if", selection: $reference) {
                    ForEach(HostedPrices.bundled.models, id: \.model) { Text("As if \($0.name)").tag($0.model) }
                }
                .pickerStyle(.menu)
                .help("Price local models' work as if on this hosted model: an estimate, never added to spend")

                Button {
                    Task { await ExportService.saveCSV(allUsage) }
                } label: {
                    Label("Export CSV", systemImage: "doc.text")
                }
                .help("Export to CSV")

                Button {
                    Task { await ExportService.saveXLSX(allUsage) }
                } label: {
                    Label("Export Excel", systemImage: "tablecells")
                }
                .help("Export to Excel")

                Button {
                    Task { await pollingService.pollNow() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(pollingService.isPolling)
            }
        }
        .navigationTitle("Claude Watch")
        .onAppear {
            NSApp.setActivationPolicy(.regular)
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
