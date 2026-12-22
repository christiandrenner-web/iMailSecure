// MailStatusWidget.swift
// Home-Screen- und Sperrbildschirm-Widget:
//   • Mailsync an/aus (interaktiver Button)
//   • Sind neue Mails gekommen, wie viele und in wie vielen Konten?
import SwiftUI
import WidgetKit

struct MailStatusEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetMailSnapshot
}

struct MailStatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> MailStatusEntry {
        MailStatusEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (MailStatusEntry) -> Void) {
        completion(MailStatusEntry(date: Date(), snapshot: WidgetSharedStore.loadSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MailStatusEntry>) -> Void) {
        let entry = MailStatusEntry(date: Date(), snapshot: WidgetSharedStore.loadSnapshot())
        // Neue Mail-Zahlen schiebt die App nach jedem Sync per reloadAllTimelines().
        // Der periodische Reload aktualisiert nur die „Stand"-Zeit.
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct MailStatusWidget: Widget {
    let kind = "iMailSecureMailStatus"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MailStatusProvider()) { entry in
            MailStatusWidgetView(entry: entry)
        }
        .configurationDisplayName("iMail Secure")
        .description("Neue Mails und Mailsync-Schalter auf einen Blick.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

private struct MailStatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MailStatusEntry

    private var snapshot: WidgetMailSnapshot { entry.snapshot }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            accessoryView
        case .systemMedium:
            mediumView
        default:
            smallView
        }
    }

    // MARK: – Home Screen klein

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "envelope.shield.fill")
                    .foregroundStyle(.tint)
                Text("iMail Secure")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                syncIndicator
            }

            Spacer(minLength: 0)

            Text("\(snapshot.unreadCount)")
                .font(.system(size: 38, weight: .bold, design: .rounded))
                .contentTransition(.numericText())

            Text(snapshot.unreadCount == 1 ? "neue Mail" : "neue Mails")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Text(accountSummary)
                .font(.caption2)
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            syncButton
        }
        .padding(12)
        .containerBackground(for: .widget) {
            Color(.secondarySystemBackground)
        }
    }

    // MARK: – Home Screen mittel

    private var mediumView: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "envelope.shield.fill")
                        .foregroundStyle(.tint)
                    Text("iMail Secure")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    syncIndicator
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(snapshot.unreadCount)")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                    Text(snapshot.unreadCount == 1 ? "neue Mail" : "neue Mails")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Text(accountSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                HStack {
                    syncButton
                    Spacer()
                    Text(standText)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            if !snapshot.perAccount.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(snapshot.perAccount.prefix(4)) { account in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(snapshot.syncEnabled ? Color.green : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(account.email)
                                .font(.caption2)
                                .lineLimit(1)
                            Spacer()
                            Text("\(account.unreadCount)")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 145)
            }
        }
        .padding(14)
        .containerBackground(for: .widget) {
            Color(.secondarySystemBackground)
        }
    }

    // MARK: – Sperrbildschirm

    private var accessoryView: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: "envelope.shield.fill")
                        .foregroundStyle(.tint)
                    Text("\(snapshot.unreadCount) neue\(snapshot.unreadCount == 1 ? "" : " Mails")")
                        .font(.headline)
                        .lineLimit(1)
                }
                Text(accountSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(intent: ToggleMailSyncIntent()) {
                Image(systemName: snapshot.syncEnabled ? "arrow.triangle.2.circlepath" : "pause.circle.fill")
                    .font(.title3)
                    .foregroundStyle(snapshot.syncEnabled ? .green : .orange)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(snapshot.syncEnabled ? "Mailsync ausschalten" : "Mailsync einschalten")
        }
        .containerBackground(for: .widget) {
            Color.clear
        }
    }

    // MARK: – Bausteine

    private var accountSummary: String {
        let count = snapshot.accountsWithNewMail
        if count == 0 {
            return "Keine neuen Mails"
        }
        if count == 1 {
            return "in 1 Konto"
        }
        return "in \(count) Konten"
    }

    private var standText: String {
        "Stand: \(snapshot.lastUpdated.formatted(date: .omitted, time: .shortened))"
    }

    private var syncIndicator: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(snapshot.syncEnabled ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(snapshot.syncEnabled ? "Sync an" : "Sync aus")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(snapshot.syncEnabled ? .green : .orange)
        }
    }

    private var syncButton: some View {
        Button(intent: ToggleMailSyncIntent()) {
            Label(
                snapshot.syncEnabled ? "Mailsync aus" : "Mailsync an",
                systemImage: snapshot.syncEnabled ? "pause.circle" : "arrow.triangle.2.circlepath"
            )
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(snapshot.syncEnabled ? "Mailsync ausschalten" : "Mailsync einschalten")
    }
}
