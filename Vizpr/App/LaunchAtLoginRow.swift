import ServiceManagement
import SwiftUI

/// The "Launch at login" toggle. It re-reads the system status when it
/// appears, after every change and whenever Vizpr becomes active, so it follows
/// the real state; a failed change reverts and says why.
struct LaunchAtLoginRow: View {
    private let loginItem: LoginItem
    @State private var status = SMAppService.Status.notRegistered
    @State private var lastError: Error?

    init(loginItem: LoginItem = LoginItem()) {
        self.loginItem = loginItem
    }

    var body: some View {
        let display = LoginItemDisplay(status: status, lastError: lastError)
        Toggle("Launch at login", isOn: Binding(get: { display.isOn }, set: change))
            .onAppear(perform: refresh)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
        if let errorMessage = display.errorMessage {
            Text(errorMessage).font(.caption).foregroundStyle(.red)
        }
        if display.needsApproval {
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
            lastError = nil
        } catch {
            lastError = error
        }
        refresh()
    }

    private func refresh() {
        status = loginItem.status
    }
}
