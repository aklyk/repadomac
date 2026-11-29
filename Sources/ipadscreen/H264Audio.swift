import AudioToolbox
import CoreMedia

enum H264Audio {
    static let samples: UInt8 = 0x55     // U
    static let timedVideo: UInt8 = 0x76  // v
    static let sampleRate = 24_000

    static func timestamp(_ time: CMTime) -> UInt32? {
        guard time.isNumeric else { return nil }
        return UInt32(truncatingIfNeeded: time.convertScale(Int32(sampleRate), method: .roundHalfAwayFromZero).value)
    }

    /// ScreenCaptureKit supplies Float32 PCM. Quantizing mono to signed 16-bit
    /// PCM takes 384 kbps and avoids codec delays on both devices.
    static func packet(_ sample: CMSampleBuffer) -> Data? {
        let frames = sample.numSamples
        guard frames > 0, frames <= 4096, let time = timestamp(sample.presentationTimeStamp),
              let format = sample.formatDescription?.audioStreamBasicDescription,
              format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 1,
              format.mSampleRate == Double(sampleRate), format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return nil }
        return try? sample.withAudioBufferList { list, _ -> Data? in
            guard let buffer = list.first, buffer.mDataByteSize >= frames * MemoryLayout<Float>.size,
                  let input = buffer.mData?.assumingMemoryBound(to: Float.self) else { return nil }
            var packet = Data(count: 4 + frames * MemoryLayout<Int16>.size)
            packet.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                bytes.storeBytes(of: time.bigEndian, as: UInt32.self)
                let output = (bytes.baseAddress! + 4).assumingMemoryBound(to: Int16.self)
                for i in 0..<frames {
                    let value = input[i]
                    output[i] = Int16(min(32767, max(-32768, (value.isFinite ? value : 0) * 32768))).littleEndian
                }
            }
            return packet
        }
    }
}
