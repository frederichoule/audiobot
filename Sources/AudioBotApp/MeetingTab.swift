import AudioBotCore
import SwiftUI

/// The meeting itself: the recording status while it records, then its title, people and notes.
struct MeetingTab: View {
    let app: AppController
    @Bindable var open: OpenMeeting
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if open.isLive {
                LiveStatusBar(app: app)
            } else if let meta = open.meta {
                details(meta)
            }
            if let error = open.error ?? (open.isLive ? app.recorder.lastError : nil) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Untitled meeting", text: $open.title)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .focused($titleFocused)
                .onSubmit { titleFocused = false }
                .onChange(of: titleFocused) { _, focused in
                    if !focused { open.commitTitle() }
                }

            VStack(alignment: .leading, spacing: 8) {
                Text("People").font(.subheadline).foregroundStyle(.secondary)
                PeopleEditor(me: app.recorder.me, people: open.participants,
                             suggestions: { app.recorder.suggestions(for: $0, excluding: open.participants) },
                             add: { open.addParticipant($0) },
                             remove: { open.removeParticipant($0) })
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Notes").font(.subheadline).foregroundStyle(.secondary)
                TextEditor(text: $open.notes)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.background.opacity(0.5)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    .overlay(alignment: .topLeading) {
                        if open.notes.isEmpty {
                            Text("Decisions, to-dos, anything to remember…")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(16)
        .onAppear {
            if open.isLive, open.title.isEmpty { titleFocused = true }
        }
        .onDisappear { open.flush() }
    }

    private func details(_ meta: MeetingMeta) -> some View {
        HStack(spacing: 6) {
            Text(meta.startedAt.formatted(date: .abbreviated, time: .shortened))
            if let duration = meta.duration { Text("· \(clockText(duration))") }
            if meta.importedFrom != nil { Text("· imported") }
            if meta.endedAt == nil { Text("· recording was cut off").foregroundStyle(.orange) }
            Spacer()
            Button {
                app.library.reveal(open.uid)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}
