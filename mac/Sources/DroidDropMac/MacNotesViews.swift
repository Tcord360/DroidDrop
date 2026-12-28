import SwiftUI

/// Settings for showing this Mac's notifications on the phone.
struct MacNotesSettings: View {
    @ObservedObject var notes: MacNotes
    @State private var choosing = false

    var body: some View {
        Section {
            Toggle(isOn: $notes.isOn) {
                Text("Show this Mac's notifications on the phone")
                Text("Also while the Mac is locked. Clearing one here clears it on the phone.")
            }
            if notes.isOn && notes.denied {
                VStack(alignment: .leading, spacing: 6) {
                    Label("macOS doesn't allow this yet", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { n, step in Text("\(n + 1). \(step)") }
                    Button("Open System Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
                    }
                }
            }
            LabeledContent {
                Button("Choose Apps…") { notes.refreshApps(); choosing = true }
                    .disabled(!notes.isOn || notes.denied)
                    .sheet(isPresented: $choosing) { MacNoteAppsView(notes: notes) }
            } label: {
                Text("Apps on this Mac")
                Text(notes.choice == MacNoteChoice() ? "All apps" : notes.choice.standard ? "All except \(notes.choice.exceptions.count)"
                     : notes.choice.exceptions.isEmpty ? "No apps" : "Only \(notes.choice.exceptions.count)")
            }
        } footer: {
            FooterText("For this, macOS wants Full Disk Access, which also opens your other files to the app. DroidDrop only reads Notification Center's list with it.")
        }
    }

    static var steps: [String] {
        let name = AppDefaults.embedded ? "MacMod's" : "DroidDrop"
        return ["Open Privacy & Security › Full Disk Access.",
                "Turn on \(name). If it isn't in the list, add it with +.",
                "If macOS offers to choose folders, choose Bypass System Protections instead.",
                "Let macOS quit and reopen \(name)."]
    }
}

/// Which of this Mac's apps show their notifications on the phone.
struct MacNoteAppsView: View {
    @ObservedObject var notes: MacNotes
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var found: [MacNoteApp] { search.isEmpty ? notes.apps : notes.apps.filter { $0.name.localizedCaseInsensitiveContains(search) } }
    private var allOn: Bool { notes.apps.allSatisfy(\.on) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Notifications for the phone").font(.headline)
                Spacer()
                Button(allOn ? "Deselect All" : "Select All") { notes.setAll(!allOn) }
            }
            TextField("Search", text: $search).textFieldStyle(.roundedBorder)
            List(found) { app in
                Toggle(app.name, isOn: Binding(get: { app.on }, set: { notes.set(app.id, $0) }))
                    .toggleStyle(.checkbox)
            }
            .listStyle(.bordered)
            FooterText("An app that's missing shows up once it has sent a notification. New ones follow the last Select All or Deselect All.")
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400, height: 520)
    }
}
