import SwiftUI
import CatalogCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ServerSettings().tabItem { Label("Server", systemImage: "server.rack") }
            DriveSettings().tabItem { Label("Drives", systemImage: "externaldrive") }
            AboutSettings().tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 480)
        .dockPresence()
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var loginItem = LoginItem.isEnabled

    var body: some View {
        @Bindable var model = model
        Form {
            Toggle("Open at login", isOn: $loginItem)
                .onChange(of: loginItem) { LoginItem.set(loginItem) }
            Toggle("Check drives less often on battery", isOn: $model.config.pauseOnBattery)
            Toggle("Full rescan once a week (on power only)", isOn: $model.config.weeklyRescan)
            Section {
                LabeledContent("Catalog files") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.store.dir]) }
                }
            } footer: {
                Text("Plugged-in drives are updated as folders change. Hidden files, system folders and files inside packages aren’t listed. Only folders are catalogued, with totals for what’s inside.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: model.config.pauseOnBattery) { model.saveConfig() }
        .onChange(of: model.config.weeklyRescan) { model.saveConfig() }
    }
}

struct ServerSettings: View {
    @Environment(AppModel.self) private var model
    @State private var server = ""
    @State private var teamKey = ""
    @State private var macName = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: model.syncStatus.label)
                if model.config.isRegistered {
                    LabeledContent("Server", value: model.config.serverURL)
                    LabeledContent("This Mac", value: model.config.deviceName)
                    LabeledContent("Waiting to upload", value: "\(model.pendingUploads)")
                }
            }
            Section(model.config.isRegistered ? "Connect again" : "Connect") {
                TextField("Server address", text: $server, prompt: Text("studio-pc:8090"))
                SecureField("Team key", text: $teamKey)
                TextField("Name for this Mac", text: $macName)
                HStack {
                    if let error { Text(error).foregroundStyle(Theme.danger).font(.system(size: 12)) }
                    Spacer()
                    if model.config.isRegistered {
                        Button("Disconnect") { model.disconnect() }
                    }
                    Button(busy ? "Connecting…" : "Connect") { Task { await connect() } }
                        .disabled(busy || server.isEmpty || teamKey.isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            server = model.config.serverURL
            macName = model.config.deviceName
        }
    }

    private func connect() async {
        busy = true; error = nil
        do {
            try await model.connect(server: server, teamKey: teamKey, macName: macName.isEmpty ? SystemInfo.computerName : macName)
            teamKey = ""
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}

struct DriveSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Tracked") {
                if model.drives.isEmpty { Text("No drives yet").foregroundStyle(.secondary) }
                ForEach(model.drives) { d in
                    HStack {
                        RecencyDot(drive: d, size: 7)
                        Text(d.name)
                        Spacer()
                        if model.isMountedHere(d.id) {
                            Button("Rescan") { model.rescanNow(d.id) }.controlSize(.small)
                        }
                        Button("Never Track") { model.setIgnored(d.id, true) }.controlSize(.small)
                    }
                }
            }
            Section {
                if model.ignoredDrives.isEmpty { Text("None").foregroundStyle(.secondary) }
                ForEach(model.ignoredDrives) { d in
                    HStack {
                        Text(d.name)
                        Spacer()
                        Button("Track Again") { model.setIgnored(d.id, false) }.controlSize(.small)
                    }
                }
            } header: {
                Text("Never tracked")
            } footer: {
                Text("SD cards, camera cards, Time Machine disks, disk images, network and internal disks are never tracked.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// First run: connect to the team server.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var server = ""
    @State private var teamKey = ""
    @State private var macName = SystemInfo.computerName
    @State private var loginItem = true
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "externaldrive.fill.badge.checkmark").font(.system(size: 34, weight: .light))
                    Text("Connect to your team’s catalog").font(.system(size: 24, weight: .bold)).tracking(-0.3)
                    Text("Every drive plugged into any of your Macs shows up here, with all its folders, even after it’s ejected.")
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 10) {
                    field("Server address", "studio-pc:8090 or 100.x.y.z:8090", text: $server)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Team key").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        SecureField("The key from the server’s .env file", text: $teamKey).textFieldStyle(.roundedBorder)
                    }
                    field("Name for this Mac", "", text: $macName)
                    Toggle("Open SSD Pety at login", isOn: $loginItem).padding(.top, 4)
                }
                if let error { Text(error).foregroundStyle(Theme.danger).font(.system(size: 12)) }
                HStack {
                    Button("Skip – use without a server for now") {
                        model.config.localOnly = true
                        model.saveConfig()
                        if loginItem { LoginItem.set(true) }
                    }
                    .buttonStyle(.link)
                    Spacer()
                    Button { Task { await connect() } } label: {
                        Text(busy ? "Connecting…" : "Connect").frame(minWidth: 90)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.primary)
                    .controlSize(.large)
                    .disabled(busy || server.isEmpty || teamKey.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(36)
            .frame(width: 520)
            .background(Theme.card, in: .rect(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline))
        }
    }

    private func field(_ label: String, _ prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder)
        }
    }

    private func connect() async {
        busy = true; error = nil
        do {
            try await model.connect(server: server, teamKey: teamKey, macName: macName.isEmpty ? SystemInfo.computerName : macName)
            if loginItem { LoginItem.set(true) }
        } catch {
            self.error = error.localizedDescription
        }
        busy = false
    }
}
