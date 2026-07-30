import SwiftUI

/// Shows what a backup file contains against what is already stored, then lets the user pick how to
/// apply it.
///
/// Restoring is the one action that can reduce history, so the comparison comes first and the
/// consequences are spelled out per option rather than hidden behind a single "Import" button.
struct ImportReviewView: View {
    let fileName: String
    let analysis: BackupService.Analysis
    let onCancel: () -> Void
    let onApply: (BackupService.Strategy) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    comparison
                    overlapDetail
                    Divider()
                    options
                }
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onCancel() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 620, height: 640)
    }

    // MARK: - Subviews

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Restore from Backup")
                .font(.headline)
            Text(fileName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(20)
    }

    private var comparison: some View {
        HStack(alignment: .top, spacing: 12) {
            summaryCard(
                title: "Backup file",
                days: analysis.fileDayCount,
                first: analysis.fileFirstDay,
                last: analysis.fileLastDay,
                cost: analysis.fileTotalCost
            )
            summaryCard(
                title: "Currently stored",
                days: analysis.storeDayCount,
                first: analysis.storeFirstDay,
                last: analysis.storeLastDay,
                cost: analysis.storeTotalCost
            )
        }
    }

    private func summaryCard(
        title: String, days: Int, first: String?, last: String?, cost: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(days) days")
                .font(.title3.weight(.medium))
            if let first, let last {
                Text("\(first) to \(last)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(Formatters.formatCost(cost))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var overlapDetail: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Overlap")
                .font(.subheadline.weight(.semibold))

            if analysis.hasOverlap {
                row("Days in both", "\(analysis.overlappingDays.count)")
                if let first = analysis.overlappingDays.first,
                   let last = analysis.overlappingDays.last {
                    row("Overlapping period", "\(first) to \(last)")
                }
                row("…where the file has more", "\(analysis.overlapFileHigher)")
                row("…where the file has less", "\(analysis.overlapFileLower)")
                row("…identical", "\(analysis.overlapEqual)")
            } else {
                Text("No overlap — the file covers days the store does not have at all.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            row("Only in the file", "\(analysis.daysOnlyInFile.count) days, \(Formatters.formatCost(analysis.costOnlyInFile))")
            row("Only in the store", "\(analysis.daysOnlyInStore.count) days")

            if analysis.overwritingWouldLoseData {
                Label(
                    "Importing as-is would reduce \(analysis.overlapFileLower) day(s) and give up "
                        + "\(Formatters.formatCost(analysis.costLostByOverwriting)) that only the store has.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.top, 4)
            }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.callout.monospacedDigit())
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How should it be applied?")
                .font(.subheadline.weight(.semibold))

            option(
                title: "Import difference only",
                detail: analysis.daysOnlyInFile.isEmpty
                    ? "Nothing to add — every day in the file is already stored."
                    : "Adds the \(analysis.daysOnlyInFile.count) day(s) the store is missing and leaves every existing day untouched. Cannot lose anything.",
                tint: .green,
                disabled: analysis.daysOnlyInFile.isEmpty
            ) { onApply(.differenceOnly) }

            option(
                title: "Import as is",
                detail: analysis.hasOverlap
                    ? "Writes all \(analysis.fileDayCount) day(s) from the file, overwriting the \(analysis.overlappingDays.count) that already exist."
                        + (analysis.overwritingWouldLoseData ? " Some stored days would end up lower than they are now." : "")
                    : "Writes all \(analysis.fileDayCount) day(s) from the file. Nothing overlaps, so nothing is overwritten.",
                tint: analysis.overwritingWouldLoseData ? .orange : .secondary,
                disabled: false
            ) { onApply(.asIs) }

            option(
                title: "Replace current database",
                detail: "Deletes all \(analysis.storeDayCount) stored day(s), including the "
                    + "\(analysis.daysOnlyInStore.count) the file does not contain, then loads the file. "
                    + "Logs still on disk are re-read on the next poll.",
                tint: .red,
                disabled: false
            ) { onApply(.replaceAll) }
        }
    }

    private func option(
        title: String,
        detail: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Apply", action: action)
                .disabled(disabled)
        }
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}
