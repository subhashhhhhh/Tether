//
//  PhoneNowPlaying.swift
//  Tether
//
//  Shows what's playing on the phone in macOS Now Playing (Control Center,
//  the menu bar's Now Playing item, the Lock Screen, and apps that read it,
//  such as notch utilities), with play, pause, skip and seek sent back to the
//  phone. The keyboard's media keys control the phone too while it's the
//  latest thing playing, as they would for any Mac app.
//
//  Settings › General › "Show phone media in Now Playing". On by default.
//

import AppKit
import Combine
import MediaPlayer

@MainActor
final class PhoneNowPlaying {
    static let shared = PhoneNowPlaying()

    static let settingKey = "tether_phone_now_playing"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    private var cancellables = Set<AnyCancellable>()
    /// The phone whose media is shown.
    private var deviceId: String?
    private var shown: Snapshot?

    private init() {}

    func start(plugin: MediaControlPlugin) {
        guard cancellables.isEmpty else { return }
        registerCommands()
        plugin.$nowPlaying
            .combineLatest(plugin.$albumArt)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] nowPlaying, albumArt in
                self?.update(nowPlaying: nowPlaying, albumArt: albumArt)
            }
            .store(in: &cancellables)
        // Turning the setting off clears Now Playing at once, and on again shows it.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak plugin] _ in
                guard let self, let plugin else { return }
                self.update(nowPlaying: plugin.nowPlaying, albumArt: plugin.albumArt)
            }
            .store(in: &cancellables)
    }

    // MARK: - State

    /// What Now Playing shows, so unchanged updates are skipped.
    struct Snapshot: Equatable {
        var deviceId: String
        var state: NowPlaying
        var artwork: Data?
    }

    /// The phone to show: one that's playing, preferring the one already
    /// shown; otherwise the one shown last while it still has a track.
    nonisolated static func pick(from nowPlaying: [String: NowPlaying], current: String?) -> String? {
        let playing = nowPlaying.filter { $0.value.hasTrack && $0.value.isPlaying }
        if let current, playing[current] != nil { return current }
        if let first = playing.keys.sorted().first { return first }
        if let current, nowPlaying[current]?.hasTrack == true { return current }
        return nil
    }

    /// The Now Playing fields for a phone's track, artwork aside.
    nonisolated static func info(for state: NowPlaying) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: state.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: state.isPlaying ? 1.0 : 0.0,
        ]
        if !state.artist.isEmpty { info[MPMediaItemPropertyArtist] = state.artist }
        if !state.album.isEmpty { info[MPMediaItemPropertyAlbumTitle] = state.album }
        if state.length > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(state.length) / 1000
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(min(max(state.position, 0), state.length)) / 1000
        } else {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        }
        return info
    }

    private func update(nowPlaying: [String: NowPlaying], albumArt: [String: Data]) {
        guard Self.isEnabled, let id = Self.pick(from: nowPlaying, current: deviceId), let state = nowPlaying[id] else {
            clear()
            return
        }
        let snapshot = Snapshot(deviceId: id, state: state, artwork: albumArt[id])
        guard snapshot != shown else { return }
        deviceId = id
        shown = snapshot

        var info = Self.info(for: state)
        if let data = snapshot.artwork, let image = NSImage(data: data) {
            nonisolated(unsafe) let art = image
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in art }
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = state.isPlaying ? .playing : .paused

        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = state.canPlay
        commands.pauseCommand.isEnabled = state.canPause
        commands.togglePlayPauseCommand.isEnabled = state.canPlay || state.canPause
        commands.nextTrackCommand.isEnabled = state.canGoNext
        commands.previousTrackCommand.isEnabled = state.canGoPrevious
        commands.changePlaybackPositionCommand.isEnabled = state.canSeek && state.length > 0
    }

    private func clear() {
        guard shown != nil || deviceId != nil else { return }
        shown = nil
        deviceId = nil
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
        let commands = MPRemoteCommandCenter.shared()
        for command in [commands.playCommand, commands.pauseCommand, commands.togglePlayPauseCommand,
                        commands.nextTrackCommand, commands.previousTrackCommand] as [MPRemoteCommand] {
            command.isEnabled = false
        }
        commands.changePlaybackPositionCommand.isEnabled = false
    }

    // MARK: - Commands

    private func registerCommands() {
        let commands = MPRemoteCommandCenter.shared()
        let actions: [(MPRemoteCommand, String)] = [
            (commands.playCommand, "Play"),
            (commands.pauseCommand, "Pause"),
            (commands.togglePlayPauseCommand, "PlayPause"),
            (commands.nextTrackCommand, "Next"),
            (commands.previousTrackCommand, "Previous"),
        ]
        for (command, action) in actions {
            command.addTarget { @Sendable _ in
                Task { @MainActor in PhoneNowPlaying.shared.send(action) }
                return .success
            }
        }
        commands.changePlaybackPositionCommand.addTarget { @Sendable event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let milliseconds = Int((event.positionTime * 1000).rounded())
            Task { @MainActor in PhoneNowPlaying.shared.seek(to: milliseconds) }
            return .success
        }
    }

    private func send(_ action: String) {
        guard let deviceId else { return }
        TetherService.shared.mediaAction(action, deviceId: deviceId)
    }

    private func seek(to milliseconds: Int) {
        guard let deviceId else { return }
        TetherService.shared.setMediaPosition(milliseconds, deviceId: deviceId)
    }
}
