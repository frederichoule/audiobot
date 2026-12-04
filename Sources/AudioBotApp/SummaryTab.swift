import AppKit
import AudioBotCore
import SwiftUI

/// The summary: generate it, see when it's out of date, and copy it.
struct SummaryTab: View {
    let app: AppController
    let open: OpenMeeting

    var body: some View {
        Group {
            if open.content == nil {
                ProgressView()
            } else if open.transcript == nil {
                placeholder(icon: "text.bubble", title: "Transcribe the meeting first",
                            text: "The summary is written from the transcript.") {
                    Button("Go to Transcription") { app.library.tab = .transcript }
                }
            } else if let job = app.jobs.running[open.uid], job.kind == .summarize, open.content?.summary == nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(job.step).foregroundStyle(.secondary)
                }
            } else if let file = open.content?.summary {
                summary(file)
            } else {
                placeholder(icon: "doc.text", title: "No summary yet",
                            text: "Claude writes it in \(Languages.name(language)) from the transcript and your notes: the key points, decisions, action items and open questions.") {
                    VStack(spacing: 8) {
                        if let failure = app.jobs.failures[open.uid] {
                            Text(failure.message).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                        }
                        generateButton(title: "Generate Summary").controlSize(.large)
                    }
                }
            }
        }
    }

    // MARK: - Summary

    private func summary(_ file: SummaryFile) -> some View {
        let s = file.summary
        let changes = open.currentContent?.summaryChanges() ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !changes.isEmpty {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("This summary is out of date").fontWeight(.semibold)
                            Text(changes.joined(separator: ". ") + ".").foregroundStyle(.secondary)
                        }
                        Spacer()
                        generateButton(title: "Regenerate")
                    }
                    .font(.callout)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.1)))
                }

                HStack(spacing: 10) {
                    // The language only when it isn't the one a new summary would be in.
                    Text("Generated \(file.generatedAt.formatted(date: .abbreviated, time: .shortened))"
                         + (file.inputs.languageCode == language ? "" : ", in \(Languages.name(file.inputs.languageCode))"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let job = app.jobs.running[open.uid], job.kind == .summarize {
                        ProgressView().controlSize(.small)
                        Text(job.step).foregroundStyle(.secondary)
                    } else if changes.isEmpty {
                        generateButton(title: "Regenerate").buttonStyle(.bordered)
                    }
                    Button("Copy as Markdown") { copy() }
                        .help("Copy the whole meeting as Markdown, as it would be exported")
                }
                .font(.callout)
                if let failure = app.jobs.failures[open.uid] {
                    Text(failure.message).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                }

                if open.title.trimmingCharacters(in: .whitespaces).isEmpty, !s.suggestedTitle.isEmpty {
                    HStack {
                        Text("Suggested title: ").foregroundStyle(.secondary) + Text(s.suggestedTitle).fontWeight(.medium)
                        Button("Use It") {
                            open.title = s.suggestedTitle
                            open.commitTitle()
                        }
                        .buttonStyle(.link)
                    }
                    .font(.callout)
                }

                section("TL;DR") { Text(s.tldr) }
                if !s.topics.isEmpty {
                    section("Key points") {
                        ForEach(Array(s.topics.enumerated()), id: \.offset) { _, topic in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(topic.title).fontWeight(.semibold)
                                bullets(topic.points)
                            }
                        }
                    }
                }
                if !s.decisions.isEmpty { section("Decisions") { bullets(s.decisions) } }
                if !s.actionItems.isEmpty {
                    section("Action items") {
                        ForEach(Array(s.actionItems.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "square").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.task)
                                    let who = [item.owner, item.due].compactMap { $0 }.joined(separator: " · ")
                                    if !who.isEmpty { Text(who).font(.callout).foregroundStyle(.secondary) }
                                }
                            }
                        }
                    }
                }
                if !s.openQuestions.isEmpty { section("Open questions") { bullets(s.openQuestions) } }
            }
            .textSelection(.enabled)
            .padding(16)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            content()
        }
    }

    private func bullets(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(item).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The language a new summary is written in.
    private var language: String { app.recorder.settings.summaryLanguageCode }

    // MARK: - Actions

    private func generateButton(title: String) -> some View {
        Button(title) {
            open.flush()
            app.jobs.start(.summarize, uid: open.uid, folder: open.folder)
        }
        .buttonStyle(.borderedProminent)
        .disabled(app.jobs.isRunning(open.uid))
    }

    private func copy() {
        guard let content = open.currentContent else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(MarkdownExporter.render(content), forType: .string)
    }

    private func placeholder<Actions: View>(icon: String, title: String, text: String,
                                            @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.title3)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 400)
            actions()
        }
        .padding(24)
    }
}
