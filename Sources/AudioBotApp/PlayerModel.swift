import AudioBotCore
import AVFoundation
import Foundation

/// Plays a meeting: both sides mixed (the two tracks share one clock, so both start at 0), with
/// the transcript block being heard.
@MainActor
@Observable
final class PlayerModel {
    private(set) var uid: String?
    private(set) var ready = false
    private(set) var isPlaying = false
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    /// The block being heard (`NamedBlock.key`).
    private(set) var currentKey: String?
    var rate: Float = 1 {
        didSet {
            player?.defaultRate = rate
            if isPlaying { player?.rate = rate }
        }
    }

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var blocks: [(start: Double, end: Double, key: String)] = []
    @ObservationIgnored private var pendingPlay: Double?
    @ObservationIgnored private var loading: Task<Void, Never>?

    /// Loads a meeting's audio, unless it's the one already loaded.
    func load(uid: String, folder: MeetingFolder, force: Bool = false) {
        guard force || uid != self.uid else { return }
        let resume = force && uid == self.uid ? time : nil
        unload()
        self.uid = uid
        loading = Task { [weak self] in
            guard let (item, length) = try? await Self.makeItem(folder), let self, self.uid == uid else { return }
            let player = AVPlayer(playerItem: item)
            player.defaultRate = rate
            self.player = player
            duration = length
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
                MainActor.assumeIsolated { self?.tick(t.seconds) }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isPlaying = false }
            }
            ready = true
            if let resume { seek(to: resume) }
            if let pendingPlay {
                self.pendingPlay = nil
                play(from: pendingPlay)
            }
        }
    }

    /// The transcript's blocks, to know which one is being heard.
    func setBlocks(_ named: [NamedBlock], uid: String) {
        guard uid == self.uid else { return }
        blocks = named.map { ($0.start, $0.end, $0.key) }.sorted { $0.start < $1.start }
        currentKey = Self.block(at: time, in: blocks)
    }

    func unload() {
        loading?.cancel()
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        uid = nil
        ready = false
        isPlaying = false
        time = 0
        duration = 0
        currentKey = nil
        blocks = []
        pendingPlay = nil
    }

    // MARK: - Controls

    /// Plays from just before `seconds`, so the first word isn't cut.
    func play(from seconds: Double) {
        guard let player else {
            pendingPlay = seconds
            return
        }
        seek(to: max(0, seconds - 0.15))
        player.play()
        isPlaying = true
    }

    func toggle() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if time >= duration - 0.1 { seek(to: 0) }
            player.play()
            isPlaying = true
        }
    }

    func skip(_ delta: Double) {
        seek(to: min(max(0, time + delta), duration))
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        tick(seconds)
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        time = seconds
        let key = Self.block(at: seconds, in: blocks)
        if key != currentKey { currentKey = key }
    }

    /// The last block that started at or before `t`, while it lasts (plus half a second).
    static func block(at t: Double, in blocks: [(start: Double, end: Double, key: String)]) -> String? {
        var low = 0
        var high = blocks.count - 1
        var found = -1
        while low <= high {
            let mid = (low + high) / 2
            if blocks[mid].start <= t { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard found >= 0, t <= blocks[found].end + 0.5 else { return nil }
        return blocks[found].key
    }

    /// Both tracks in one composition, each from time 0.
    private static func makeItem(_ folder: MeetingFolder) async throws -> (AVPlayerItem, Double) {
        let composition = AVMutableComposition()
        var longest = 0.0
        for track in Track.allCases {
            let url = folder.audioForUpload(track)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let range = try await source.load(.timeRange)
            let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try target?.insertTimeRange(range, of: source, at: .zero)
            longest = max(longest, range.duration.seconds)
        }
        guard !composition.tracks.isEmpty else { throw AudioBotError("No audio in \(folder.url.path)") }
        let item = AVPlayerItem(asset: composition)
        item.audioTimePitchAlgorithm = .timeDomain
        return (item, longest)
    }
}
