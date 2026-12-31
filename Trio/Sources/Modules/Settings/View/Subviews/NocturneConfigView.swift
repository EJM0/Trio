import SwiftUI

struct NocturneConfigView: View {
    let manager: NocturneManager

    @State private var url = ""
    @State private var token = ""
    @State private var isConnected = false
    @State private var isConnecting = false
    @State private var error: String?

    @Environment(\.colorScheme) var colorScheme
    @Environment(AppState.self) var appState

    var body: some View {
        Form {
            Section(
                header: Text("Nocturne"),
                footer: Text(
                    "Uploads heart rate, steps and sleep from Apple Health to Nocturne about every 15 minutes, starting with the last 90 days. In Nocturne, create an API token under Settings, Connectors & apps, with read & write for Heart rate, Step count and Sleep."
                )
            ) {
                if isConnected {
                    LabeledContent("Connected to", value: url)
                    Button("Disconnect", role: .destructive) {
                        manager.disconnect()
                        isConnected = false
                    }
                } else {
                    TextField("URL", text: $url)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("API token", text: $token)
                    Button {
                        Task { await connect() }
                    } label: {
                        if isConnecting { ProgressView() } else { Text("Connect") }
                    }
                    .disabled(url.isEmpty || token.isEmpty || isConnecting)
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .listRowBackground(Color.chart)
        }
        .scrollContentBackground(.hidden)
        .background(appState.trioBackgroundColor(for: colorScheme).ignoresSafeArea())
        .navigationTitle("Nocturne")
        .onAppear {
            isConnected = manager.isConnected
            url = manager.url ?? ""
        }
    }

    private func connect() async {
        isConnecting = true
        error = nil
        do {
            try await manager.connect(url: url, token: token)
            url = manager.url ?? url
            token = ""
            isConnected = true
        } catch {
            self.error = error.localizedDescription
        }
        isConnecting = false
    }
}
