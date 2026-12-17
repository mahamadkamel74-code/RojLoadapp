// Replace the whole `struct AppsView` in Extras.swift with this one.

struct AppsView: View {
    @ObservedObject var store = SignedStore.shared
    @State var installingID: UUID?
    @State var message = ""

    var body: some View {
        if store.items.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: "square.grid.2x2").font(.system(size: 44)).foregroundStyle(Theme.shared.c1)
                Text("No signed apps yet").font(.title3.bold())
                Text("Apps you sign with RojLoad are kept here, with a 7-day countdown for Apple ID signing.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(30).glass(28)
        } else {
            VStack(spacing: 12) {
                if !message.isEmpty {
                    Text(message).font(.footnote).textSelection(.enabled)
                        .foregroundStyle(message.hasPrefix("Error") ? Color.red : Color.secondary)
                        .multilineTextAlignment(.center)
                }
                ForEach(store.items) { item in row(item) }
            }
        }
    }

    func install(_ item: SignedItem) {
        guard installingID == nil else { return }
        installingID = item.id
        message = "Installing \(item.name)… keep RojLoad open."

        Task { @MainActor in
            do {
                try await Installer.install(ipa: store.url(item))
                message = "Installed \(item.name). Look for it on your Home Screen."
            } catch {
                message = "Error: \(error.localizedDescription)"
            }
            installingID = nil
        }
    }

    func row(_ item: SignedItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "app.fill").font(.title2).frame(width: 48, height: 48)
                .background(sunGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.headline).lineLimit(1)
                Text(item.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let d = store.daysLeft(item) {
                    Text(d == 0 ? "Expired, sign again" : "Expires in \(d) day\(d == 1 ? "" : "s")")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(d <= 1 ? Color.red : Color.green)
                } else {
                    Text(item.date.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if installingID == item.id {
                ProgressView()
            } else {
                Button { install(item) } label: {
                    Image(systemName: "arrow.down.app.fill").font(.title3).foregroundStyle(Theme.shared.c1)
                }
                .disabled(installingID != nil)
            }
            Button { FileShare.present(store.url(item)) } label: { Image(systemName: "square.and.arrow.up").font(.title3) }
            Button { store.remove(item) } label: { Image(systemName: "trash").font(.title3).foregroundStyle(.red) }
        }
        .buttonStyle(.plain)
        .padding(14).glass(24)
    }
}
