import SDSCard
import SwiftUI

struct SettingsView: View {
    @State private var user = ""
    @State private var password = ""
    @State private var status: String?
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                TextField("User", text: $user)
                SecureField("Password", text: $password)
                HStack {
                    if let status {
                        Text(status).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Save to Keychain", action: save)
                        .disabled(user.isEmpty || password.isEmpty)
                }
            } header: {
                Text("Uniden update server")
            } footer: {
                Text("The login for ftp.homepatrol.com, where Uniden publishes master databases and firmware. Kept in your Keychain (\"\(UpdateLogin.keychainService)\"), shared with the sdscard tool.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical, 8)
        .task {
            guard !loaded else { return }
            loaded = true
            if let login = try? UpdateLogin.keychainLogin() {
                user = login.user
                password = login.password
                status = "Stored in the Keychain."
            } else {
                status = "No login stored yet."
            }
        }
    }

    private func save() {
        do {
            try UpdateLogin.store(FTPLogin(user: user, password: password))
            status = "Saved."
        } catch {
            status = "Not saved: \(error)"
        }
    }
}
