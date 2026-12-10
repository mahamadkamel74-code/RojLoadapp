import SwiftUI
import UniformTypeIdentifiers

@main
struct RojLoadApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @AppStorage("channel") var channel = "nightly"
    @AppStorage("appleID") var appleID = ""
    @AppStorage("ssRepo") var ssRepo = "SideStore/SideStore"
    @AppStorage("lcRepo") var lcRepo = "LiveContainer/LiveContainer"
    @State var status = ""
    @State var picking = false
    @State var shareURL: URL?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16)
                                .fill(LinearGradient(colors: [.orange, .red], startPoint: .topLeading, endPoint: .bottomTrailing))
                            Image(systemName: "sun.max.fill").font(.title).foregroundColor(.white)
                        }.frame(width: 56, height: 56)
                        VStack(alignment: .leading) {
                            Text("RojLoad").font(.title2.bold())
                            Text("Sideload helper").foregroundColor(.secondary)
                        }
                    }
                }.listRowBackground(Color.clear)

                Section("Install") {
                    Button("SideStore (\(channel))") { Task { await install(ssRepo) } }
                    Button("LiveContainer (\(channel))") { Task { await install(lcRepo) } }
                }

                Section("My IPA") {
                    Button("Choose IPA file") { picking = true }
                    if let u = shareURL {
                        ShareLink(item: u) {
                            Label("Send to SideStore / LiveContainer", systemImage: "square.and.arrow.up")
                        }
                    }
                }

                Section("Pairing / Apple ID / p12") {
                    Text("SideStore does the Apple ID sign-in, certificate and pairing file itself. Make sure Developer Mode and LocalDevVPN are on.")
                        .font(.footnote).foregroundColor(.secondary)
                    Link("Open SideStore", destination: URL(string: "sidestore://")!)
                }

                Section("Settings") {
                    Picker("Channel", selection: $channel) {
                        Text("nightly").tag("nightly")
                        Text("alpha").tag("alpha")
                    }.pickerStyle(.segmented)
                    TextField("Apple ID email (no password)", text: $appleID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("SideStore repo", text: $ssRepo)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("LiveContainer repo", text: $lcRepo)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }

                if !status.isEmpty { Section { Text(status).font(.footnote) } }
            }
            .navigationTitle("RojLoad")
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { r in
                if case .success(let u) = r {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    let dst = FileManager.default.temporaryDirectory.appendingPathComponent(u.lastPathComponent)
                    try? FileManager.default.removeItem(at: dst)
                    do {
                        try FileManager.default.copyItem(at: u, to: dst)
                        shareURL = dst
                        status = "Ready: \(u.lastPathComponent)"
                    } catch { status = "Error: \(error.localizedDescription)" }
                }
            }
        }
    }

    @MainActor
    func install(_ repo: String) async {
        status = "Searching \(repo) (\(channel))..."
        guard let api = URL(string: "https://api.github.com/repos/\(repo)/releases/tags/\(channel)") else { return }
        do {
            let (d, _) = try await URLSession.shared.data(from: api)
            guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let assets = j["assets"] as? [[String: Any]],
                  let a = assets.first(where: { ($0["name"] as? String ?? "").hasSuffix(".ipa") }),
                  let u = a["browser_download_url"] as? String else {
                status = "No .ipa found for tag '\(channel)' in \(repo)"
                return
            }
            let enc = u.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? u
            if let l = URL(string: "sidestore://install?url=\(enc)") {
                _ = await UIApplication.shared.open(l)
            }
            status = "Sent to SideStore"
        } catch { status = "Error: \(error.localizedDescription)" }
    }
}
