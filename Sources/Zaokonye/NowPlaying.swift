import Foundation
import SnowCore

/// Songs that wake the easter egg.
enum EasterEgg: Equatable {
    /// «Jingle Bells», «Jingle Bell Rock»… — Santa's sleigh flies by, garlands flash, snowmen dance.
    case jingleBells
    /// «Let It Snow! Let It Snow! Let It Snow!» — a heavy, soft, windless snowfall.
    case letItSnow

    var toastTitle: String {
        switch self {
        case .jingleBells: return T("Jingle Bells! Сани уже в пути", "Jingle Bells! The sleigh is on its way")
        case .letItSnow: return T("Let it snow — пусть идёт", "Let it snow")
        }
    }

    var toastSymbol: String {
        switch self {
        case .jingleBells: return "bell.and.waves.left.and.right"
        case .letItSnow: return "cloud.snow.fill"
        }
    }

    /// Normalised title/artist → egg. Matches Latin and Cyrillic spellings, ignores case and punctuation.
    static func match(title: String, artist: String = "") -> EasterEgg? {
        let text = (title + " " + artist).lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        let title = title.lowercased()
        if title.contains("jingle bell") || text.contains("jingle bell") || text.contains("джингл белл") ||
            text.contains("бубенцы") { return .jingleBells }
        if text.contains("let it snow") || text.contains("летит снег") || text.contains("лет ит сноу") {
            return .letItSnow
        }
        return nil
    }
}

/// Listens to what the music players announce. Spotify and Apple Music post distributed notifications with
/// the track name and play state on every change — no permissions, no polling, nothing leaves the Mac.
/// Browsers (YouTube, Яндекс Музыка в браузере) don't announce tracks, so they are not seen.
@MainActor
final class NowPlayingWatcher {
    var onChange: ((EasterEgg?) -> Void)?
    private(set) var current: EasterEgg?
    private var observers: [NSObjectProtocol] = []
    /// Last known state per player, so pausing Spotify doesn't end an egg started by Music and vice versa.
    private var players: [String: EasterEgg?] = [:]

    private static let sources = [
        "com.spotify.client.PlaybackStateChanged",
        "com.apple.Music.playerInfo",
        "com.apple.iTunes.playerInfo"
    ]

    func setActive(_ active: Bool) {
        if active, observers.isEmpty {
            let center = DistributedNotificationCenter.default()
            for name in Self.sources {
                observers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                    let info = note.userInfo ?? [:]
                    let state = (info["Player State"] as? String) ?? ""
                    let title = (info["Name"] as? String) ?? ""
                    let artist = (info["Artist"] as? String) ?? ""
                    let source = note.name.rawValue
                    MainActor.assumeIsolated { self?.update(source: source, playing: state == "Playing", title: title, artist: artist) }
                })
            }
        } else if !active, !observers.isEmpty {
            observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
            observers = []
            players = [:]
            publish(nil)
        }
    }

    /// Also used by `--diagnostics --egg` and tests.
    func update(source: String, playing: Bool, title: String, artist: String) {
        players[source] = playing ? EasterEgg.match(title: title, artist: artist) : nil
        publish(players.values.compactMap { $0 }.first)
    }

    private func publish(_ egg: EasterEgg?) {
        guard egg != current else { return }
        current = egg
        onChange?(egg)
    }
}
