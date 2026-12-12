import SwiftUI

/// Shows every certificate on the Apple ID. A free account only allows a couple of them,
/// so this is where you remove the ones you do not need.
struct CertificatePicker: View {
    @ObservedObject var apple = AppleService.shared
    @State var pending: CertRow?

    var body: some View {
        ZStack {
            BackgroundView()
            ScrollView {
                VStack(spacing: 14) {
                    SheetHeader(title: "My certificates")
                    Text("A free Apple ID allows only a few development certificates. Remove the ones you no longer use.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)

                    PrimaryButton(title: "Refresh", busy: apple.busy) {
                        Task { await apple.listCertificates() }
                    }.disabled(apple.busy || !apple.isLoggedIn)

                    ForEach(apple.certRows) { row in
                        HStack(spacing: 12) {
                            Image(systemName: row.isMine ? "checkmark.seal.fill" : "seal")
                                .font(.title3).foregroundStyle(row.isMine ? Color.green : Color.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(row.isMine ? "Used by RojLoad" : "Made by another app or computer")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { pending = row } label: {
                                Image(systemName: "trash").font(.title3).foregroundStyle(.red)
                            }.buttonStyle(.plain).disabled(apple.busy)
                        }
                        .padding(14).glass(20)
                    }

                    if !apple.status.isEmpty {
                        Text(apple.status).font(.footnote).textSelection(.enabled)
                            .foregroundStyle(apple.status.hasPrefix("Error") ? Color.red : Color.secondary)
                            .multilineTextAlignment(.center)
                    }
                }.padding(20)
            }
        }
        .task { if apple.isLoggedIn { await apple.listCertificates() } }
        .confirmationDialog("Revoke this certificate?", isPresented: Binding(get: { pending != nil },
                                                                              set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible) {
            Button("Revoke", role: .destructive) {
                if let p = pending { Task { await apple.revokeCertificate(serial: p.id) } }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("Apps signed with it will stop opening.")
        }
    }
}
