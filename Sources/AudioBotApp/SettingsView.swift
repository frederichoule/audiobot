import AppKit
import AudioBotCore
import SwiftUI

/// You, and the people you meet. Saved to ~/Library/Application Support/AudioBot/settings.json,
/// shared with the command-line tool.
struct SettingsView: View {
    @Bindable var model: RecorderModel

    var body: some View {
        Form {
            Section {
                TextField("Name", text: meName, prompt: Text(NSFullUserName()))
                AliasField(aliases: model.settings.me?.aliases ?? []) { aliases in
                    var me = model.settings.me ?? Person(name: model.me?.name ?? "")
                    me.aliases = aliases
                    model.settings.me = me
                }
            } header: {
                Text("You")
            } footer: {
                Text("Your microphone is always you, and your name is never given to anyone else.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ForEach(Array(model.settings.people.enumerated()), id: \.offset) { i, person in
                    HStack {
                        TextField("Name", text: personName(i), prompt: Text("Full name"))
                        AliasField(aliases: person.aliases) { aliases in
                            if i < model.settings.people.count { model.settings.people[i].aliases = aliases }
                        }
                        Button {
                            model.settings.people.remove(at: i)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                }
                Button("Add Person") {
                    model.settings.people.append(Person(name: ""))
                }
            } header: {
                Text("People you meet")
            } footer: {
                Text("Pick them when listing who is in a meeting. Nicknames help name speakers (\"Jo\" for Jonathan).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    if let folder = model.settings.exportFolderURL {
                        Image(systemName: "folder")
                        Text(folder.path).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text("No folder chosen").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Choose…") { _ = LibraryModel.chooseExportFolder() }
                    if model.settings.exportFolder != nil {
                        Button("Show in Finder") {
                            if let folder = model.settings.exportFolderURL { NSWorkspace.shared.open(folder) }
                        }
                    }
                }
            } header: {
                Text("Export")
            } footer: {
                Text("Export a meeting with the Export button, or by right-clicking it in the list. It's saved here as one Markdown file: title, date, people, summary, notes and the transcript with names. An Obsidian vault works well.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                KeyRow(name: .elevenlabs, label: "ElevenLabs", purpose: "transcribes")
                KeyRow(name: .anthropic, label: "Anthropic", purpose: "names speakers, summarizes")
            } header: {
                Text("API keys")
            } footer: {
                Text("Saved in your Keychain, shared with the command-line tool. The first time AudioBot uses a key saved by the command-line tool, macOS asks: choose Always Allow.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 640)
        .onDisappear {
            // Drop rows left empty.
            model.settings.people.removeAll { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        }
    }

    private var meName: Binding<String> {
        Binding(
            get: { model.settings.me?.name ?? "" },
            set: { name in
                var me = model.settings.me ?? Person(name: "")
                me.name = name
                model.settings.me = me
            })
    }

    private func personName(_ i: Int) -> Binding<String> {
        Binding(
            get: { i < model.settings.people.count ? model.settings.people[i].name : "" },
            set: { if i < model.settings.people.count { model.settings.people[i].name = $0 } })
    }
}

/// Nicknames as comma-separated text. Keeps what is typed (trailing commas included) and reports
/// the parsed list on each change.
private struct AliasField: View {
    let aliases: [String]
    let onChange: ([String]) -> Void
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        TextField("Also called", text: $text, prompt: Text("Nicknames, comma-separated"))
            .onAppear {
                if !loaded {
                    text = aliases.joined(separator: ", ")
                    loaded = true
                }
            }
            .onChange(of: text) { _, new in
                onChange(new.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            }
    }
}

/// One API key: whether it's saved, and a field to save a new one. Checking doesn't read the key,
/// so it never makes macOS ask for Keychain access.
private struct KeyRow: View {
    let name: SecretName
    let label: String
    let purpose: String
    @State private var isSet: Bool?
    @State private var value = ""
    @State private var message: String?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                Text(purpose).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch isSet {
            case true?: Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon)
            case false?: Text("Missing").foregroundStyle(.orange)
            case nil: EmptyView()
            }
            SecureField("Paste a new key", text: $value)
                .frame(width: 200)
                .onSubmit(save)
            Button("Save", action: save).disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .help(message ?? "")
        .task { await refresh() }
    }

    private func refresh() async {
        let name = self.name
        isSet = await Task.detached { Secrets.isSet(name) }.value
    }

    private func save() {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let name = self.name
        Task {
            do {
                try await Task.detached { try Secrets.set(name, value: key) }.value
                value = ""
                message = nil
            } catch {
                message = error.localizedDescription
            }
            await refresh()
        }
    }
}
