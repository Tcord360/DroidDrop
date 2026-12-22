import CoreMedia
import Foundation

/// The two ways H.264 is packed: Android puts a start code before each piece, Apple its length.
enum VideoPacking {
    /// The pieces between start codes (00 00 01, with or without another 00 before it).
    static func pieces(_ data: Data) -> [Data] {
        var found: [Data] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            var start = -1
            var i = 0
            func add(to end: Int) {
                guard start >= 0 else { return }
                var e = end
                while e > start, b[e - 1] == 0 { e -= 1 }
                if e > start { found.append(Data(b[start..<e])) }
            }
            while i + 2 < b.count {
                if b[i + 2] > 1 { i += 3; continue }
                if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                    add(to: i)
                    start = i + 3
                    i += 3
                } else { i += 1 }
            }
            add(to: b.count)
        }
        return found
    }

    static func withLengths(_ data: Data) -> Data {
        var out = Data(capacity: data.count + 16)
        for p in pieces(data) where [1, 5].contains(p[p.startIndex] & 31) {
            withUnsafeBytes(of: UInt32(p.count).bigEndian) { out.append(contentsOf: $0) }
            out.append(p)
        }
        return out
    }

    static func withStartCodes(_ data: Data) -> Data {
        let data = Data(data)
        var out = Data(capacity: data.count + 16)
        var i = 0
        while i + 4 <= data.count {
            let n = data[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, i + 4 + n <= data.count else { break }
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(data[(i + 4)..<(i + 4 + n)])
            i += 4 + n
        }
        return out
    }

    static func format(_ config: Data) -> CMVideoFormatDescription? {
        let all = pieces(config)
        guard let sps = all.first(where: { $0[$0.startIndex] & 31 == 7 }), let pps = all.first(where: { $0[$0.startIndex] & 31 == 8 }) else { return nil }
        var format: CMVideoFormatDescription?
        let a = [UInt8](sps), b = [UInt8](pps)
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                var pointers = [a.baseAddress!, b.baseAddress!]
                var sizes = [a.count, b.count]
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: &pointers,
                                                                    parameterSetSizes: &sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        return format
    }

    /// SPS and PPS with start codes, as Android wants them.
    static func config(_ format: CMFormatDescription) -> Data? {
        var count = 0
        CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                           parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
        var out = Data()
        for i in 0..<count {
            var p: UnsafePointer<UInt8>?
            var n = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n,
                                                                     parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
            out.append(contentsOf: [0, 0, 0, 1])
            out.append(p, count: n)
        }
        return out.isEmpty ? nil : out
    }

    /// A picture to show right away.
    static func sample(_ frame: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let bytes = withLengths(frame)
        guard !bytes.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              bytes.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes.count) }) == noErr
        else { return nil }
        var sample: CMSampleBuffer?
        var size = bytes.count
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                        sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary], let first = all.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
