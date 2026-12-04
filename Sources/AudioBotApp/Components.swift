import AppKit
import AudioBotCore
import SwiftUI

/// A red line of the live audio level (yours and the meeting's together), scrolling right to left
/// over the last five seconds.
struct LevelGraph: View {
    let history: LevelHistory

    var body: some View {
        let samples = history.samples
        Canvas { context, size in
            guard samples.count > 1 else { return }
            let step = size.width / CGFloat(samples.count - 1)
            var line = Path()
            for (i, value) in samples.enumerated() {
                let point = CGPoint(x: CGFloat(i) * step, y: size.height - 1 - CGFloat(value) * (size.height - 2))
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [.red.opacity(0.3), .red.opacity(0.02)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(.red), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .accessibilityLabel("Audio level")
    }
}

/// A name in a capsule, with a button to remove it.
struct PersonChip: View {
    let name: String
    var note: String?
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text(name)
            if let note {
                Text(note).foregroundStyle(.secondary)
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove \(name)")
            }
        }
        .font(.callout)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quaternary))
    }
}

/// You, the others as chips, and a field to add someone, with suggestions from your people.
/// Nicknames match when typing but aren't shown.
struct PeopleEditor: View {
    let me: Person?
    let people: [String]
    let suggestions: (String) -> [Person]
    let add: (String) -> Void
    let remove: (String) -> Void
    @State private var newName = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6) {
                if let me {
                    PersonChip(name: me.name, note: "you")
                }
                ForEach(people.filter { !(me?.isNamed($0) ?? false) }, id: \.self) { name in
                    PersonChip(name: name) { remove(name) }
                }
                TextField("Add someone…", text: $newName)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .frame(width: 140)
                    .padding(.vertical, 3)
                    .focused($focused)
                    .onSubmit {
                        add(newName)
                        newName = ""
                        focused = true
                    }
            }
            let matches = newName.isEmpty ? [] : suggestions(newName)
            if !matches.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(matches, id: \.name) { person in
                        Button {
                            add(person.name)
                            newName = ""
                            focused = true
                        } label: {
                            Label(person.name, systemImage: "plus")
                                .font(.callout)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .overlay(Capsule().strokeBorder(.separator))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Lays its views out in rows, left to right, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(width: bounds.width, subviews: subviews)
        for (subview, origin) in zip(subviews, layout.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                          proposal: ProposedViewSize(subview.sizeThatFits(.unspecified)))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (origins, CGSize(width: widest, height: y + rowHeight))
    }
}

/// A steady color per person (or per unknown voice), so the same speaker always looks the same.
enum SpeakerColor {
    private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo, .mint, .cyan]

    static func color(name: String?, label: String) -> Color {
        if label == SpeakerLabel.me && name == nil { return .gray }
        let key = name.map(TextFold.key) ?? "voice-\(label)"
        let sum = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[sum % palette.count]
    }
}

/// 75 -> "1:15", 3725 -> "1:02:05".
func clockText(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}
