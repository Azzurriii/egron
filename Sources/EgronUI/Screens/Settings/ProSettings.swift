import SwiftUI
import AppKit
import EgronCore

struct ProSettings: View {
    @Environment(AppModel.self) private var model

    @State private var notice: SettingsNotice?
    @State private var confirmRemoveLicense = false

    var body: some View {
        Form {
            Section {
                if let record = model.license.record {
                    LabeledContent("Egron Pro") {
                        Text("Active on this Mac").foregroundStyle(Theme.allowed)
                    }
                    LabeledContent("License key") { Text(record.displayKey).font(.egMonoSmall).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let email = record.customerEmail {
                        LabeledContent("Licensed to") { Text(email).foregroundStyle(.secondary).textSelection(.enabled) }
                    }
                    LabeledContent("This Mac") { Text(record.deviceLabel).foregroundStyle(.secondary) }
                    LabeledContent("Manage devices and receipts") {
                        HStack {
                            Button("Customer Portal…") { NSWorkspace.shared.open(EgronStore.customerPortalURL) }
                            Button("Deactivate", role: .destructive) { deactivateLicense() }.disabled(model.licenseBusy)
                        }
                    }
                } else {
                    LabeledContent("Egron Pro") {
                        Button("Buy Egron Pro…") { NSWorkspace.shared.open(EgronStore.checkoutURL) }
                    }
                    LicenseKeyForm()
                }
            } footer: {
                if model.license.record != nil {
                    Text("Deactivate to move the license to another Mac.")
                } else {
                    Text("Pro adds profiles, blocklists, traffic export, application groups and rules import and export. One purchase, up to 5 Macs.")
                }
            }
        }
        .formStyle(.grouped)
        .settingsNotice($notice)
        .confirmationDialog("Couldn’t reach Polar", isPresented: $confirmRemoveLicense, titleVisibility: .visible) {
            Button("Remove from This Mac", role: .destructive) { removeLicenseLocally() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Egron can remove the license from this Mac now, but its device slot stays in use until you free it in Polar’s customer portal.")
        }
    }

    private func deactivateLicense() {
        Task {
            do { try await model.deactivateLicense() }
            catch let error as LicenseError where error.isTransient { confirmRemoveLicense = true }
            catch { notice = SettingsNotice(title: "Couldn’t deactivate the license", message: error.localizedDescription) }
        }
    }

    private func removeLicenseLocally() {
        do { try model.removeLicenseFromThisMac() }
        catch { notice = SettingsNotice(title: "Couldn’t remove the license", message: error.localizedDescription) }
    }
}
