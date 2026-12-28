import SwiftUI
import EgronCore

/// Offers the DB-IP city database while the map only knows countries. Nothing is downloaded until the user clicks.
struct CityDatabasePrompt: View {
    @Environment(AppModel.self) private var model
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            CityDatabaseActions(compact: true)
            if !model.isDownloadingCityDatabase {
                Button("Not Now", action: onDismiss).buttonStyle(.borderless).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch model.cityDatabaseActivity {
        case .downloading: String(localized: "Downloading the city database")
        case .failed: String(localized: "The city database could not be downloaded")
        case .idle: String(localized: "See cities, not just countries")
        }
    }

    private var message: String {
        switch model.cityDatabaseActivity {
        case .downloading: String(localized: "Pins move to cities as soon as it is ready. You can keep using Egron.")
        case .failed(let reason): reason
        case .idle: String(localized: "Download the free DB-IP City Lite database (about 60 MB). Egron contacts \(DBIPDatabase.host) only for this, and lookups stay on this Mac.")
        }
    }
}

/// Download, progress, cancel and retry for the city database, shared by the map prompt and Settings.
struct CityDatabaseActions: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        switch model.cityDatabaseActivity {
        case .downloading(let fraction):
            HStack(spacing: Theme.Spacing.s) {
                if fraction >= 1 {
                    ProgressView().controlSize(.small)
                    Text("Unpacking").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView(value: fraction).frame(width: compact ? 90 : 120)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).font(.caption).foregroundStyle(.secondary).tabularNumbers()
                }
                Button("Cancel") { model.cancelCityDatabaseDownload() }
            }
        case .failed:
            Button("Try Again") { model.downloadCityDatabase() }
        case .idle:
            if let db = model.geoDatabase, db.isDownloaded {
                if DBIPDatabase.isUpdateDue(installedBuild: db.buildDate, now: Date()) {
                    Button("Update Now") { model.downloadCityDatabase() }
                } else {
                    Text("Up to date").foregroundStyle(.secondary)
                }
            } else {
                Button("Download") { model.downloadCityDatabase() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
