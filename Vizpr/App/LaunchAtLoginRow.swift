import ServiceManagement
import SwiftUI

/// The "Launch at login" toggle. It re-reads the system status when it
/// appears and after every change, so it always shows the real state; a failed
/// change reverts and says why.
struct LaunchAtLoginRow: View {
    private let loginItem: LoginItem
    @State private var isEnabled = false
    @State private var needsApproval = false
    @State private var errorMessage: String?

    init(loginItem: LoginItem = LoginItem()) {
        self.loginItem = loginItem
    }

    var body: some View {
        Toggle("Launch at login", isOn: Binding(get: { isEnabled }, set: change))
            .onAppear(perform: refresh)
        if let errorMessage {
            Text(errorMessage).font(.caption).foregroundStyle(.red)
        } else if needsApproval {
            HStack {
                Text("macOS needs your approval before Vizpr can launch at login.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open Login Items Settings") { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }

    private func change(to enabled: Bool) {
        do {
            try loginItem.setEnabled(enabled)
            errorMessage = nil
        } catch {
            errorMessage = "Couldn't change launch at login: \(error.localizedDescription)"
        }
        refresh()
    }

    private func refresh() {
        isEnabled = loginItem.isEnabled
        needsApproval = loginItem.needsApproval
    }
}
