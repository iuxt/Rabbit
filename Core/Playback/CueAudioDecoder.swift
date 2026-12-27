import AVFoundation
import SFBAudioEngine

// SFBAudioEngine 0.13 counts the completed region twice at EOF. A CUE
// segment never loops. Keep the unknown-position sentinel before open.
private final class CueRegionDecoder: AudioRegionDecoder {
    override var position: AVAudioFramePosition {
        let frames = super.position
        let end = length
        return end >= 0 ? min(frames, end) : frames
    }
}

/// Builds a decoder with its own seek origin and EOF for a virtual CUE track.
enum CueAudioDecoder {
    static func make(segment: CueTrackSegment) throws -> AudioRegionDecoder {
        let decoder = try AudioDecoder(url: segment.sourceURL)
        try decoder.open()
        let rate = decoder.processingFormat.sampleRate
        guard rate.isFinite, rate > 0,
              segment.start.isFinite, segment.end.isFinite,
              segment.start >= 0, segment.end > segment.start,
              segment.end * rate < Double(Int64.max) else { throw AudioPlayerError.invalidFormat }
        let startFrame = AVAudioFramePosition((segment.start * rate).rounded())
        let endFrame = min(decoder.length, AVAudioFramePosition((segment.end * rate).rounded()))
        guard endFrame > startFrame else { throw AudioPlayerError.invalidFormat }
        return try CueRegionDecoder(decoder: decoder, startFrame: startFrame,
                                    frameLength: endFrame - startFrame)
    }
}
