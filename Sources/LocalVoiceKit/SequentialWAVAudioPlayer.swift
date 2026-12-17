//
//  SequentialWAVAudioPlayer.swift
//  LocalClicky
//
//  Shared sequential WAV playback queue backed by AVAudioPlayer. Used by both
//  in-process sherpa-onnx TTS clients and the loopback Studio Speech Server so
//  streamed sentences play back-to-back without overlapping or race-induced cutoffs.
//

import AVFoundation
import Foundation

@MainActor
public final class SequentialWAVAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private struct QueuedClip {
        let wav: Data
        let id: Int?
        /// Silence prepended at the front of the clip, so the first word is heard
        /// this long after playback begins.
        let leadInSilenceSeconds: Double
    }

    private var clipQueue: [QueuedClip] = []
    private var player: AVAudioPlayer?
    public private(set) var isPlaying: Bool = false

    /// Called on the main actor when a clip queued with a non-nil `clipID` actually begins playing.
    public var onClipStart: (@MainActor (SpeechClipStart) -> Void)?

    @discardableResult
    public func enqueue(wav: Data, clipID: Int?, leadInSilenceSeconds: Double = 0) -> Bool {
        guard !wav.isEmpty else { return false }
        clipQueue.append(
            QueuedClip(
                wav: wav,
                id: clipID,
                leadInSilenceSeconds: max(0, leadInSilenceSeconds)
            )
        )
        isPlaying = true
        return startNextIfIdle()
    }

    public func stopPlayback() {
        clipQueue.removeAll()
        player?.stop()
        player = nil
        isPlaying = false
    }

    /// Starts the next queued clip *only when nothing is currently the active
    /// player*. Advancement between clips is otherwise driven solely by the
    /// finish-delegate (guarded by player identity), preventing a stale delegate
    /// callback from nil-ing out a newly-started player mid-sentence.
    @discardableResult
    private func startNextIfIdle() -> Bool {
        guard player == nil else { return true }
        guard !clipQueue.isEmpty else {
            isPlaying = false
            return true
        }

        let clip = clipQueue.removeFirst()
        do {
            let newPlayer = try AVAudioPlayer(data: clip.wav)
            newPlayer.delegate = self
            newPlayer.prepareToPlay()
            player = newPlayer
            isPlaying = true

            // If playback cannot start, the finish-delegate never fires — drop the clip
            // and advance so `isPlaying` never wedges true forever.
            if newPlayer.play() {
                if let id = clip.id {
                    onClipStart?(SpeechClipStart(id: id, audibleIn: clip.leadInSilenceSeconds))
                }
                return true
            } else {
                player = nil
                startNextIfIdle()
                return false
            }
        } catch {
            player = nil
            startNextIfIdle()
            return false
        }
    }

    // Delegate callbacks arrive off the main actor — hop back before touching state.
    public nonisolated func audioPlayerDidFinishPlaying(_ finishedPlayer: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            // Only advance when the player that finished is still the active one;
            // a stale callback from an already-superseded clip must not nil out
            // (and thus silence) the clip currently playing.
            guard self.player === finishedPlayer else { return }
            self.player = nil
            self.startNextIfIdle()
        }
    }
}
