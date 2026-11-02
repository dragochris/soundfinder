import AVFoundation
import Foundation

/// The tempo of an Ableton Link session (Ableton Live, Logic Pro and many apps on the network): SoundFinder joins
/// as a peer that only listens, with start/stop sync on so it knows when the others play.
nonisolated final class LinkClock: TempoSource, @unchecked Sendable {
    private var link: abl_link?
    private var session: abl_link_session_state?

    func start() {
        guard link == nil else { return }
        let created = abl_link_create(120)
        abl_link_enable_start_stop_sync(created, true)
        abl_link_enable(created, true)
        link = created
        session = abl_link_create_session_state()
    }

    func stop() {
        if let link {
            abl_link_enable(link, false)
            abl_link_destroy(link)
        }
        if let session { abl_link_destroy_session_state(session) }
        link = nil
        session = nil
    }

    deinit { stop() }

    var connections: Int { link.map { Int(abl_link_num_peers($0)) } ?? 0 }

    func state(atHostTime hostTime: UInt64) -> TempoState? {
        guard let link, let session, abl_link_num_peers(link) > 0 else { return nil }
        abl_link_capture_app_session_state(link, session)
        // Link's clock counts microseconds from the same host clock: move "now" to the time asked for
        let now = mach_absolute_time()
        let offset = AVAudioTime.seconds(forHostTime: max(hostTime, now)) - AVAudioTime.seconds(forHostTime: min(hostTime, now))
        let micros = abl_link_clock_micros(link) + Int64((hostTime >= now ? offset : -offset) * 1_000_000)
        return TempoState(
            bpm: abl_link_tempo(session), isPlaying: abl_link_is_playing(session),
            beat: abl_link_beat_at_time(session, micros, DAWSync.beatsPerBar))
    }
}
