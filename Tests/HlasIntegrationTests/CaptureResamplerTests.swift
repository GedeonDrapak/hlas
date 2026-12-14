import AVFoundation
import CoreMedia
import Testing
@testable import Hlas

@Suite("Capture buffer reuse")
struct CaptureResamplerTests {
    private func sample(_ format: AVAudioFormat, frames: Int, amplitude: Float) throws -> CMSampleBuffer {
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        pcm.frameLength = pcm.frameCapacity
        for channel in 0..<Int(format.channelCount) {
            pcm.floatChannelData![channel].initialize(repeating: amplitude, count: frames)
        }
        var result: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: format.formatDescription, sampleCount: frames,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &result)
        try #require(status == noErr)
        let buffer = try #require(result)
        try #require(CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr)
        try #require(CMSampleBufferSetDataReady(buffer) == noErr)
        return buffer
    }

    @Test func stereoMonoAndChangingFrameSizes() throws {
        var resampler = CaptureResampler()
        for (rate, channels) in [(48_000.0, 2), (44_100, 1), (16_000, 1), (8_000, 1)] {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate,
                                                     channels: AVAudioChannelCount(channels)))
            var previous: AVAudioPCMBuffer?
            var received = 0, input = 0
            for frames in [2048, 1024, 512, 2048, 4096, 2048] {
                let amplitude: Float = frames == 512 ? -0.3 : 0.2
                let block = try sample(format, frames: frames, amplitude: amplitude)
                let converted = resampler.convert(block)
                let output = try #require(converted)
                if let previous, frames < 4096 { #expect(previous === output) }
                previous = output
                #expect(output.format.sampleRate == 16000)
                #expect(output.format.channelCount == 1)
                let count = Int(output.frameLength)
                try #require(count > 0)
                #expect(abs(output.floatChannelData![0][count/2] - amplitude) < 0.01)
                received += count
                input += frames
            }
            #expect(abs(Double(received) - Double(input) * 16_000 / rate) < 100)
        }
    }
}
