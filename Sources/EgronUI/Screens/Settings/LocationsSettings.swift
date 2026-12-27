import SwiftUI
import EgronCore

struct LocationsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Show approximate locations", isOn: model.setting(\.showLocations))
                LabeledContent {
                    Picker("Your location on the map", selection: model.setting(\.homeLocationSource)) {
                        ForEach(HomeLocationSource.allCases, id: \.self) { Text(LocalizedStringKey($0.title)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Your location on the map")
                    if let status = homeLocationStatus { Text(status) }
                }
                if model.settings.homeLocationSource == .locationServices {
                    switch model.homeLocationState {
                    case .denied?:
                        LabeledContent("Location access is off") {
                            Button("Open Settings…") { model.openLocationPrivacySettings() }
                        }
                    case .failed?:
                        LabeledContent("Location unavailable") {
                            Button("Try Again") { model.refreshLocationServicesFix() }
                        }
                    default: EmptyView()
                    }
                }
            }
            Section {
                LabeledContent("Location database") {
                    Text(model.geoDatabaseDescription ?? String(localized: "None loaded")).foregroundStyle(.secondary)
                }
                LabeledContent {
                    Text(model.networkDatabaseDate.map { String(localized: "\($0.formatted(.dateTime.month(.wide).year())) release") } ?? String(localized: "None loaded"))
                        .foregroundStyle(.secondary)
                } label: {
                    Text("Network database")
                    if let reason = model.networkDatabaseUpdateError, model.settings.updateCityDatabaseMonthly {
                        Text(String(localized: "Monthly update failed: \(reason)"))
                    }
                }
                if model.canDownloadCityDatabase {
                    LabeledContent {
                        HStack(spacing: Theme.Spacing.s) {
                            CityDatabaseActions()
                            if model.hasDownloadedCityDatabase && !model.isDownloadingCityDatabase {
                                Button("Remove") { model.removeCityDatabase() }
                            }
                        }
                    } label: {
                        Text("City database")
                        Text(cityDatabaseStatus)
                    }
                    Toggle("Update the databases monthly", isOn: model.setting(\.updateCityDatabaseMonthly))
                        .disabled(!model.hasDownloadedCityDatabase)
                }
                LabeledContent {
                    Button("Reveal in Finder") { model.revealGeoIPFolder() }
                } label: {
                    Text("Your own database")
                    Text("Put a city-level .mmdb file in this folder")
                }
            } header: {
                Text("Database")
            } footer: {
                Text("IP geolocation and networks by DB-IP (CC BY 4.0), map by Natural Earth, flags by flag-icons (MIT).").font(.caption)
            }
        }
        .formStyle(.grouped)
    }

    /// Nil while a row below shows the problem with its fix.
    private var homeLocationStatus: String? {
        switch model.settings.homeLocationSource {
        case .region:
            return model.regionHomeLocationName ?? String(localized: "No country set in Language & Region")
        case .pinned:
            return model.settings.pinnedHomeLocation.map(Self.coordinates) ?? String(localized: "Right-click the map to set your location")
        case .locationServices:
            switch model.homeLocationState {
            case .located?: return String(localized: "Located")
            case .locating?, nil: return String(localized: "Locating…")
            case .notDetermined?: return String(localized: "Waiting for permission")
            case .denied?, .failed?: return nil
            }
        }
    }

    /// Always with a decimal point: a decimal comma would blur into the comma between latitude and longitude.
    private static func coordinates(_ p: GeoPoint) -> String {
        let lat = String(format: "%.2f° %@", abs(p.latitude), p.latitude >= 0 ? "N" : "S")
        let lon = String(format: "%.2f° %@", abs(p.longitude), p.longitude >= 0 ? "E" : "W")
        return "\(lat), \(lon)"
    }

    private var cityDatabaseStatus: String {
        if case .failed(let reason) = model.cityDatabaseActivity { return reason }
        if let reason = model.cityDatabaseUpdateError, model.settings.updateCityDatabaseMonthly { return String(localized: "Monthly update failed: \(reason)") }
        guard let db = model.geoDatabase, db.isDownloaded else {
            return model.geoDatabase?.isCityLevel == true ? String(localized: "Using your own city database") : String(localized: "Not downloaded, locations are by country")
        }
        return String(localized: "Downloaded, \(db.buildDate.formatted(.dateTime.month(.wide).year())) release")
    }
}
