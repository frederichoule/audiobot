import AudioBotCore
import SwiftUI

/// The transcript, by speaker. Transcribing starts only from here (it sends the audio to the
/// cloud). Click a block to hear it; click a name to fix who said it.
struct TranscriptTab: View {
    let app: AppController
    let open: OpenMeeting
    @State private var naming: NamingTarget?
    @State private var newName = ""

    enum NamingTarget: Identifiable {
        case voice(String)
        case block(String)

        var id: String {
            switch self {
            case .voice(let label): "voice-\(label)"
            case .block(let key): "block-\(key)"
            }
        }
    }

    var body: some View {
        Group {
            if open.content == nil {
                ProgressView()
            } else if let transcript = open.transcript {
                VStack(spacing: 0) {
                    header(transcript)
                    Divider()
                    blocks(transcript)
                }
            } else {
                notTranscribed
            }
        }
        .alert("New person", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
               presenting: naming) { target in
            TextField("Full name", text: $newName)
            Button("Add") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                switch target {
                case .voice(let label): open.setVoiceName(label, to: name)
                case .block(let key): open.setBlockName(key, to: name)
                }
                newName = ""
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    // MARK: - Not transcribed yet

    private var notTranscribed: some View {
        VStack(spacing: 14) {
            if let job = app.jobs.running[open.uid] {
                ProgressView()
                Text(job.step).foregroundStyle(.secondary)
            } else {
                Image(systemName: "text.bubble").font(.largeTitle).foregroundStyle(.secondary)
                Text("Not transcribed yet").font(.title3)
                inPersonToggle
                if let failure = app.jobs.failures[open.uid] {
                    Text(failure.message)
                        .foregroundStyle(.red)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                        .textSelection(.enabled)
                }
                Button(app.jobs.failures[open.uid] != nil ? "Try Again" : "Transcribe") {
                    open.flush()
                    app.jobs.start(.transcribe, uid: open.uid, folder: open.folder)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(24)
    }

    /// Others spoke in the room: split the mic track by voice. On by itself when the meeting audio
    /// is silent.
    private var inPersonToggle: some View {
        Toggle("Others spoke in the room", isOn: Binding(get: { open.splitsMic }, set: { open.setInPerson($0) }))
            .disabled(app.jobs.isRunning(open.uid))
            .help("Split your microphone by voice, for people in the room with you.")
    }

    // MARK: - Header: voices

    private func header(_ transcript: NamedTranscript) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6) {
                ForEach(transcript.labels.filter { $0 != SpeakerLabel.me }, id: \.self) { label in
                    voiceChip(label, transcript: transcript)
                }
            }
            HStack(spacing: 8) {
                if let job = app.jobs.running[open.uid] {
                    ProgressView().controlSize(.small)
                    Text(job.step).foregroundStyle(.secondary)
                } else {
                    if open.content?.micSplitIsStale == true {
                        Button("Transcribe My Microphone Again") {
                            open.flush()
                            app.jobs.start(.transcribe, uid: open.uid, folder: open.folder)
                        }
                        .buttonStyle(.bordered)
                        .tint(.accentColor)
                        .help("Send your microphone again, then name the speakers again. Names you chose are reset.")
                    }
                    Button(open.peopleChangedSinceNaming ? "Name the Speakers Again (people changed)" : "Name the Speakers Again") {
                        open.flush()
                        app.jobs.start(.identify, uid: open.uid, folder: open.folder)
                    }
                    .buttonStyle(.bordered)
                    .tint(open.peopleChangedSinceNaming ? .accentColor : nil)
                    .help("Ask Claude again, with the meeting's people. The names you chose stay.")
                    if let failure = app.jobs.failures[open.uid] {
                        Text(failure.message).foregroundStyle(.red).lineLimit(2).textSelection(.enabled)
                    }
                }
                Spacer()
                inPersonToggle
            }
            .font(.callout)
        }
        .padding(12)
    }

    private func voiceChip(_ label: String, transcript: NamedTranscript) -> some View {
        let naming = open.content?.naming
        let name = naming?.voiceName(label)
        let guess = open.content?.resolver?.resolution.speakers.first { $0.label == label }
        let chosen = open.content?.edits.voices[label] != nil
        let detail = chosen ? "named by you" : (name != nil ? guess?.confidence : nil)
        return Menu {
            voiceMenu(label)
        } label: {
            HStack(spacing: 5) {
                Circle().fill(SpeakerColor.color(name: name, label: label)).frame(width: 8, height: 8)
                if showsRoomGlyph(label) {
                    Image(systemName: "mic").imageScale(.small).foregroundStyle(.secondary)
                        .help("In the room: heard on your microphone")
                }
                Text("\(label) ·").foregroundStyle(.secondary)
                Text(name ?? "Unknown")
                if let detail { Text(detail).foregroundStyle(.tertiary) }
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(.quaternary))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(guess?.evidence ?? "No name found for this voice.")
    }

    /// A room voice in a meeting that also has meeting-audio voices: marked, to tell them apart.
    private func showsRoomGlyph(_ label: String) -> Bool {
        guard let merged = open.content?.merged, merged.isRoomVoice(label) else { return false }
        return merged.speakers.contains { !merged.isRoomVoice($0) }
    }

    // MARK: - Blocks

    private func blocks(_ transcript: NamedTranscript) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(transcript.blocks) { block in
                    BlockRow(block: block, isCurrent: app.player.currentKey == block.key) {
                        speakerMenu(block)
                    } play: {
                        app.player.play(from: block.start)
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder private func speakerMenu(_ block: NamedBlock) -> some View {
        if !block.isMe {
            Section("Everything said by voice \(block.label)") {
                voiceMenu(block.label)
            }
        }
        Section("Only this block") {
            meButton(for: block.label) { open.setBlockName(block.key, to: $0) }
            peopleButtons { open.setBlockName(block.key, to: $0) }
            Button("New Person…") { naming = .block(block.key) }
            Button("Unknown") { open.setBlockName(block.key, to: "") }
            if block.hasOwnName {
                Divider()
                Button("Use the Voice's Name") { open.setBlockName(block.key, to: nil) }
            }
        }
    }

    @ViewBuilder private func voiceMenu(_ label: String) -> some View {
        meButton(for: label) { open.setVoiceName(label, to: $0) }
        peopleButtons { open.setVoiceName(label, to: $0) }
        Button("New Person…") { naming = .voice(label) }
        Button("Unknown") { open.setVoiceName(label, to: "") }
        if open.content?.edits.voices[label] != nil {
            Divider()
            Button("Use the Automatic Name") { open.setVoiceName(label, to: nil) }
        }
    }

    /// You, for a voice heard on your microphone when it was split by voice.
    @ViewBuilder private func meButton(for label: String, _ choose: @escaping (String) -> Void) -> some View {
        if open.content?.merged?.isRoomVoice(label) == true, let me = app.recorder.me {
            Button("Me (\(me.name))") { choose(me.name) }
            Divider()
        }
    }

    @ViewBuilder private func peopleButtons(_ choose: @escaping (String) -> Void) -> some View {
        let choices = open.nameChoices
        ForEach(choices.meeting, id: \.self) { name in
            Button(name) { choose(name) }
        }
        if !choices.others.isEmpty {
            Menu("Other People") {
                ForEach(choices.others, id: \.self) { name in
                    Button(name) { choose(name) }
                }
            }
        }
    }
}

/// One block: time, who (a menu to fix it), and what was said. Click it to play from there.
struct BlockRow<MenuContent: View>: View {
    let block: NamedBlock
    let isCurrent: Bool
    @ViewBuilder let menu: () -> MenuContent
    let play: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(TimeFormat.hms(block.start))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Menu {
                    menu()
                } label: {
                    HStack(spacing: 4) {
                        Text(block.displayName)
                        if block.hasOwnName { Image(systemName: "pin.fill").imageScale(.small) }
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(SpeakerColor.color(name: block.name, label: block.label))
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Change who said this")
                Text(block.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(isCurrent ? Color.accentColor.opacity(0.12) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: play)
        .contextMenu {
            Button("Play from Here", action: play)
            Button("Copy Text") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(block.displayName): \(block.text)", forType: .string)
            }
        }
    }
}
