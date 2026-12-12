import SwiftUI

/// Shown when the Apple ID already has 2 certificates (the free account limit).
struct CertificatePickerView: View {
    @ObservedObject var apple = AppleService.shared
    @Environment(\.dismiss) var dismiss
    @State var rows: [CertRow] = []
    @State var loading = true
    @State var pending: CertRow?
    @State var showConfirm = false
    @State var message = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("A free Apple ID can only have 2 certificates, and both are in use. RojLoad needs one free place, so choose one to revoke.")
                    Text("Apps signed with the certificate you revoke (for example LiveContainer or StikDebug) will stop opening until you refresh them in SideInstaller or SideStore. If you are not sure, close this screen and import the p12 exported from SideInstaller instead.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Certificates on \(apple.appleID)") {
                    if loading { ProgressView() }
                    ForEach(rows) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.name).font(.headline)
                                Text("Serial …\(String(r.serial.suffix(8)))").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Revoke", role: .destructive) { pending = r; showConfirm = true }
                                .buttonStyle(.bordered).disabled(loading)
                        }
                    }
                }
                if !message.isEmpty { Section { Text(message).font(.footnote) } }
            }
            .navigationTitle("Certificate limit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Close") { dismiss() } } }
            .task { await load() }
            .alert("Revoke this certificate?", isPresented: $showConfirm) {
                Button("Revoke", role: .destructive) { if let r = pending { Task { await revoke(r) } } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(pending?.name ?? "")\nApps signed with it will stop opening until they are refreshed.")
            }
        }
    }

    func load() async {
        loading = true
        rows = await apple.listCertificates()
        loading = false
    }

    func revoke(_ r: CertRow) async {
        loading = true
        let ok = await apple.revokeCertificate(serial: r.serial)
        if ok {
            message = "Revoked. Creating the RojLoad certificate…"
            await apple.ensureCertificate(force: false)
            message = apple.status
            rows = await apple.listCertificates()
            loading = false
            if apple.hasP12 {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                dismiss()
            }
        } else {
            message = apple.status
            loading = false
        }
    }
}
