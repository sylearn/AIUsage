import Foundation

// MARK: - Zstandard decoder
// DeepSeek Harness 的会话文件是一串独立的 Zstandard 帧，系统的 Compression 框架不支持这种格式。
// 这里按 RFC 8878 实现解压（不含压缩，也不支持字典）。所有长度与下标都先检查再访问，坏数据只会抛错。
// 帧尾带校验和时逐帧核对：解码有任何偏差都会表现为 checksumMismatch，而不会给出错误的内容。
// 实现为可复用的对象：同一个文件的多帧共用输出缓冲区与各种解码表。

final class ZstdDecoder {
    enum Failure: Error, Equatable {
        case corrupted
        /// 需要字典，或窗口超过 128 MB。
        case unsupported
        case checksumMismatch
    }

    private static let magic: UInt32 = 0xFD2F_B528
    private static let skippableMagic: UInt32 = 0x184D_2A50
    private static let maxBlockSize = 128 * 1024
    private static let maxWindowSize = 128 * 1024 * 1024

    private var output: UnsafeMutableRawPointer?
    private var capacity = 0
    private var count = 0
    private let literals = UnsafeMutablePointer<UInt8>.allocate(capacity: ZstdDecoder.maxBlockSize)

    private var huffman: HuffmanTable?
    private var literalLengths: FSETable?
    private var offsets: FSETable?
    private var matchLengths: FSETable?
    private var recent = (1, 4, 8)

    init() {}

    deinit {
        output?.deallocate()
        literals.deallocate()
    }

    // MARK: Frames

    /// offset 处这一帧（含校验和）占用的字节数；末尾的帧还没写完时返回 nil。
    static func frameLength(in data: UnsafeRawBufferPointer, at offset: Int) throws -> Int? {
        guard offset + 4 <= data.count else { return nil }
        let word = data.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
        if word & 0xFFFF_FFF0 == skippableMagic {
            guard offset + 8 <= data.count else { return nil }
            let length = 8 + Int(data.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self).littleEndian)
            return offset + length <= data.count ? length : nil
        }
        guard word == magic else { throw Failure.corrupted }
        guard let header = try Header(data, at: offset + 4) else { return nil }
        var position = offset + 4 + header.length
        while true {
            guard position + 3 <= data.count else { return nil }
            let block = BlockHeader(data, at: position)
            position += 3 + block.storedSize
            if block.isLast { break }
        }
        if header.hasChecksum { position += 4 }
        return position <= data.count ? position - offset : nil
    }

    /// 解压一帧，解出的内容分块交给 onBytes（指针只在回调期间有效）。校验和在最后核对，抛错时之前交出的内容作废。
    func decode(_ frame: UnsafeRawBufferPointer, onBytes: (UnsafeRawBufferPointer) -> Void) throws {
        guard frame.count >= 4 else { throw Failure.corrupted }
        let word = frame.loadUnaligned(fromByteOffset: 0, as: UInt32.self).littleEndian
        if word & 0xFFFF_FFF0 == Self.skippableMagic { return }
        guard word == Self.magic, let header = try Header(frame, at: 4) else { throw Failure.corrupted }
        guard header.dictionaryID == 0, header.windowSize <= Self.maxWindowSize else { throw Failure.unsupported }

        count = 0
        huffman = nil
        literalLengths = nil
        offsets = nil
        matchLengths = nil
        recent = (1, 4, 8)
        reserve(header.windowSize)
        let blockLimit = min(Self.maxBlockSize, max(header.windowSize, 1))

        var hash = XXHash64()
        var total: UInt64 = 0
        var position = 4 + header.length
        while true {
            guard position + 3 <= frame.count else { throw Failure.corrupted }
            let block = BlockHeader(frame, at: position)
            position += 3
            guard position + block.storedSize <= frame.count else { throw Failure.corrupted }
            let body = UnsafeRawBufferPointer(rebasing: frame[position..<position + block.storedSize])
            position += block.storedSize
            makeRoom(window: header.windowSize)
            let start = count
            switch block.kind {
            case 0:
                guard block.size <= Self.maxBlockSize else { throw Failure.corrupted }
                if let base = body.baseAddress { append(base, count: block.size) }
            case 1:
                guard block.size <= Self.maxBlockSize, let output else { throw Failure.corrupted }
                memset(output + count, Int32(body[0]), block.size)
                count += block.size
            case 2:
                try decodeBlock(body, limit: blockLimit, window: header.windowSize)
            default:
                throw Failure.corrupted
            }
            if count > start, let output {
                let chunk = UnsafeRawBufferPointer(start: output + start, count: count - start)
                total += UInt64(chunk.count)
                if header.hasChecksum { hash.update(chunk) }
                onBytes(chunk)
            }
            if block.isLast { break }
        }
        if let expected = header.contentSize, expected != total { throw Failure.corrupted }
        if header.hasChecksum {
            guard position + 4 <= frame.count else { throw Failure.corrupted }
            let stored = frame.loadUnaligned(fromByteOffset: position, as: UInt32.self).littleEndian
            guard stored == UInt32(truncatingIfNeeded: hash.digest()) else { throw Failure.checksumMismatch }
        }
    }

    private struct Header {
        var length = 0
        var windowSize = 0
        var contentSize: UInt64?
        var dictionaryID: UInt32 = 0
        var hasChecksum = false

        init?(_ data: UnsafeRawBufferPointer, at start: Int) throws {
            guard start < data.count else { return nil }
            let descriptor = data[start]
            guard descriptor & 0x08 == 0 else { throw Failure.corrupted }
            let isSingle = descriptor & 0x20 != 0
            hasChecksum = descriptor & 0x04 != 0
            let dictionaryBytes = [0, 1, 2, 4][Int(descriptor & 3)]
            let sizeBytes = [isSingle ? 1 : 0, 2, 4, 8][Int(descriptor >> 6)]
            length = 1 + (isSingle ? 0 : 1) + dictionaryBytes + sizeBytes
            guard start + length <= data.count else { return nil }

            var position = start + 1
            func value(_ bytes: Int) -> UInt64 {
                var result: UInt64 = 0
                for index in 0..<bytes { result |= UInt64(data[position + index]) << UInt64(8 * index) }
                position += bytes
                return result
            }
            if !isSingle {
                let window = Int(value(1))
                let base = 1 << (10 + window >> 3)
                windowSize = base + base / 8 * (window & 7)
            }
            dictionaryID = UInt32(value(dictionaryBytes))
            if sizeBytes > 0 {
                let size = value(sizeBytes) + (sizeBytes == 2 ? 256 : 0)
                contentSize = size
                if isSingle { windowSize = Int(clamping: size) }
            }
        }
    }

    private struct BlockHeader {
        let isLast: Bool
        let kind: Int
        /// 原样块与压缩块是存储长度，重复块是展开后的长度。
        let size: Int
        var storedSize: Int { kind == 1 ? 1 : size }

        init(_ data: UnsafeRawBufferPointer, at position: Int) {
            let value = Int(data[position]) | Int(data[position + 1]) << 8 | Int(data[position + 2]) << 16
            isLast = value & 1 != 0
            kind = value >> 1 & 3
            size = value >> 3
        }
    }

    // MARK: Output window

    private func reserve(_ window: Int) {
        let needed = window + 2 * Self.maxBlockSize
        guard needed > capacity else { return }
        output?.deallocate()
        output = .allocate(byteCount: needed, alignment: 16)
        capacity = needed
    }

    /// 保证还能写下一个最大的块；放不下时只留窗口范围内的内容。
    private func makeRoom(window: Int) {
        guard capacity - count < Self.maxBlockSize, let output else { return }
        let keep = min(count, window)
        memmove(output, output + (count - keep), keep)
        count = keep
    }

    private func append(_ source: UnsafeRawPointer, count length: Int) {
        guard length > 0, let output else { return }
        memcpy(output + count, source, length)
        count += length
    }

    // MARK: Compressed block

    private func decodeBlock(_ body: UnsafeRawBufferPointer, limit: Int, window: Int) throws {
        var position = 0
        let literalCount = try decodeLiterals(body, position: &position, limit: limit)
        let blockStart = count

        guard position < body.count else { throw Failure.corrupted }
        var sequences = Int(body[position])
        position += 1
        if sequences >= 128 {
            guard position < body.count else { throw Failure.corrupted }
            if sequences < 255 {
                sequences = (sequences - 128) << 8 + Int(body[position])
                position += 1
            } else {
                guard position + 2 <= body.count else { throw Failure.corrupted }
                sequences = Int(body[position]) + Int(body[position + 1]) << 8 + 0x7F00
                position += 2
            }
        }
        guard sequences > 0 else {
            guard position == body.count else { throw Failure.corrupted }
            append(literals, count: literalCount)
            return
        }

        guard position < body.count else { throw Failure.corrupted }
        let modes = body[position]
        position += 1
        guard modes & 3 == 0 else { throw Failure.corrupted }
        literalLengths = try table(mode: modes >> 6, codes: .literalLength, current: literalLengths, body, position: &position)
        offsets = try table(mode: modes >> 4 & 3, codes: .offset, current: offsets, body, position: &position)
        matchLengths = try table(mode: modes >> 2 & 3, codes: .matchLength, current: matchLengths, body, position: &position)
        guard let literalLengths, let offsets, let matchLengths, let output else { throw Failure.corrupted }

        var bits = try ReverseBits(body, from: position, to: body.count)
        var literalState = bits.read(literalLengths.accuracy)
        var offsetState = bits.read(offsets.accuracy)
        var matchState = bits.read(matchLengths.accuracy)
        guard bits.remaining >= 0 else { throw Failure.corrupted }

        var consumed = 0
        for index in 0..<sequences {
            let offsetCode = Int(offsets[offsetState].symbol)
            let matchCode = Int(matchLengths[matchState].symbol)
            let literalCode = Int(literalLengths[literalState].symbol)
            guard offsetCode <= 31, matchCode <= 52, literalCode <= 35 else { throw Failure.corrupted }
            let offsetValue = 1 << offsetCode + bits.read(offsetCode)
            let matchLength = Codes.matchBase[matchCode] + bits.read(Codes.matchBits[matchCode])
            let literalLength = Codes.literalBase[literalCode] + bits.read(Codes.literalBits[literalCode])
            if index + 1 < sequences {
                literalState = literalLengths.next(literalState, &bits)
                matchState = matchLengths.next(matchState, &bits)
                offsetState = offsets.next(offsetState, &bits)
            }
            guard bits.remaining >= 0 else { throw Failure.corrupted }

            let offset = try resolveOffset(offsetValue, literalLength: literalLength)
            guard literalLength <= literalCount - consumed,
                  count - blockStart + literalLength + matchLength <= limit else { throw Failure.corrupted }
            append(literals + consumed, count: literalLength)
            consumed += literalLength
            guard offset <= count, offset <= max(window, 1) else { throw Failure.corrupted }

            let target = (output + count).assumingMemoryBound(to: UInt8.self)
            let source = target - offset
            if offset >= matchLength {
                memcpy(target, source, matchLength)
            } else {
                // 源与目标重叠：逐字节复制正是要的「重复前文」效果。
                for index in 0..<matchLength { target[index] = source[index] }
            }
            count += matchLength
        }
        guard bits.remaining == 0 else { throw Failure.corrupted }
        let rest = literalCount - consumed
        guard count - blockStart + rest <= limit else { throw Failure.corrupted }
        append(literals + consumed, count: rest)
    }

    /// 偏移 1–3 指最近用过的三个偏移，字面量为空时错后一位。
    private func resolveOffset(_ value: Int, literalLength: Int) throws -> Int {
        guard value <= 3 else {
            recent = (value - 3, recent.0, recent.1)
            return value - 3
        }
        let offset: Int
        switch value - 1 + (literalLength == 0 ? 1 : 0) {
        case 0:
            return recent.0
        case 1:
            offset = recent.1
            recent = (offset, recent.0, recent.2)
        case 2:
            offset = recent.2
            recent = (offset, recent.0, recent.1)
        default:
            offset = recent.0 - 1
            recent = (offset, recent.0, recent.1)
        }
        guard offset > 0 else { throw Failure.corrupted }
        return offset
    }

    // MARK: Literals

    private func decodeLiterals(_ body: UnsafeRawBufferPointer, position: inout Int, limit: Int) throws -> Int {
        guard let first = body.first.map(Int.init) else { throw Failure.corrupted }
        let kind = first & 3
        let format = first >> 2 & 3
        func header(_ bytes: Int) throws -> Int {
            guard bytes <= body.count else { throw Failure.corrupted }
            return (0..<bytes).reduce(0) { $0 | Int(body[$1]) << (8 * $1) }
        }

        if kind < 2 {
            let bytes = format == 1 ? 2 : (format == 3 ? 3 : 1)
            let size = try header(bytes) >> (bytes == 1 ? 3 : 4)
            position = bytes
            guard size <= limit else { throw Failure.corrupted }
            if kind == 0 {
                guard position + size <= body.count else { throw Failure.corrupted }
                if size > 0, let base = body.baseAddress { memcpy(literals, base + position, size) }
                position += size
            } else {
                guard position < body.count else { throw Failure.corrupted }
                memset(literals, Int32(body[position]), size)
                position += 1
            }
            return size
        }

        let bytes = format < 2 ? 3 : format + 2
        let width = format < 2 ? 10 : (format == 2 ? 14 : 18)
        let value = try header(bytes) >> 4
        let size = value & (1 << width - 1)
        let end = bytes + value >> width
        position = bytes
        guard size <= limit, end <= body.count else { throw Failure.corrupted }
        if kind == 2 { huffman = try HuffmanTable(body, position: &position, end: end) }
        guard let huffman else { throw Failure.corrupted }

        if format == 0 {
            try huffman.decode(body, from: position, to: end, into: literals, count: size)
        } else {
            guard position + 6 <= end else { throw Failure.corrupted }
            let sizes = (0..<3).map { Int(body[position + 2 * $0]) | Int(body[position + 2 * $0 + 1]) << 8 }
            let part = (size + 3) / 4
            guard part * 3 <= size else { throw Failure.corrupted }
            var start = position + 6
            for index in 0..<4 {
                let stop = index < 3 ? start + sizes[index] : end
                guard stop <= end else { throw Failure.corrupted }
                try huffman.decode(body, from: start, to: stop, into: literals + part * index,
                                   count: index < 3 ? part : size - 3 * part)
                start = stop
            }
        }
        position = end
        return size
    }

    // MARK: Sequence tables

    private func table(mode: UInt8, codes: Codes, current: FSETable?,
                       _ body: UnsafeRawBufferPointer, position: inout Int) throws -> FSETable {
        switch mode {
        case 0:
            return codes.predefined
        case 1:
            guard position < body.count, Int(body[position]) <= codes.maxSymbol else { throw Failure.corrupted }
            position += 1
            return FSETable(repeating: body[position - 1])
        case 2:
            return try FSETable(body, position: &position, end: body.count,
                                maxAccuracy: codes.maxAccuracy, maxSymbol: codes.maxSymbol)
        default:
            guard let current else { throw Failure.corrupted }
            return current
        }
    }

    private enum Codes {
        case literalLength, offset, matchLength

        var maxAccuracy: Int { self == .offset ? 8 : 9 }
        var maxSymbol: Int {
            switch self {
            case .literalLength: return 35
            case .offset: return 31
            case .matchLength: return 52
            }
        }

        var predefined: FSETable {
            switch self {
            case .literalLength: return Self.defaultLiteralLengths
            case .offset: return Self.defaultOffsets
            case .matchLength: return Self.defaultMatchLengths
            }
        }

        private static let defaultLiteralLengths = FSETable(accuracy: 6, counts: [
            4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1
        ])
        private static let defaultOffsets = FSETable(accuracy: 5, counts: [
            1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1
        ])
        private static let defaultMatchLengths = FSETable(accuracy: 6, counts: [
            1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1
        ])

        static let literalBase = Array(0...15) + [
            16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768, 65536
        ]
        static let literalBits = [Int](repeating: 0, count: 16) + [
            1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16
        ]
        static let matchBase = Array(3...34) + [
            35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099, 8195, 16387, 32771, 65539
        ]
        static let matchBits = [Int](repeating: 0, count: 32) + [
            1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16
        ]
    }
}

// MARK: - Bit readers

/// 从末尾往前读的位流：最后一个字节里最高的 1 是结束标记。读过头时补 0，由 remaining 变负体现。
private struct ReverseBits {
    private let base: UnsafeRawPointer
    private let size: Int
    private(set) var remaining: Int

    init(_ data: UnsafeRawBufferPointer, from start: Int, to end: Int) throws {
        guard start < end, end <= data.count, let address = data.baseAddress, data[end - 1] != 0 else {
            throw ZstdDecoder.Failure.corrupted
        }
        base = address + start
        size = end - start
        remaining = size * 8 - data[end - 1].leadingZeroBitCount - 1
    }

    /// 接下来的 width 位（不超过 56）。
    @inline(__always)
    func peek(_ width: Int) -> Int {
        let start = remaining - width
        if start >= 0 { return bits(at: start) & (1 << width - 1) }
        guard remaining > 0 else { return 0 }
        return (bits(at: 0) & (1 << remaining - 1)) << -start
    }

    @inline(__always)
    mutating func skip(_ width: Int) { remaining -= width }

    @inline(__always)
    mutating func read(_ width: Int) -> Int {
        defer { remaining -= width }
        return width == 0 ? 0 : peek(width)
    }

    @inline(__always)
    private func bits(at position: Int) -> Int {
        let byte = position >> 3
        if byte + 8 <= size {
            let word = (base + byte).loadUnaligned(as: UInt64.self).littleEndian
            return Int(truncatingIfNeeded: word >> UInt64(position & 7))
        }
        var word: UInt64 = 0
        for index in byte..<size {
            word |= UInt64((base + index).load(as: UInt8.self)) << UInt64(8 * (index - byte))
        }
        return Int(truncatingIfNeeded: word >> UInt64(position & 7))
    }
}

// MARK: - FSE

private struct FSETable {
    struct Entry {
        var symbol: UInt8 = 0
        var bits: UInt8 = 0
        var base: UInt16 = 0
    }

    let accuracy: Int
    private var entries: [Entry]

    subscript(state: Int) -> Entry { entries[state] }

    @inline(__always)
    func next(_ state: Int, _ bits: inout ReverseBits) -> Int {
        let entry = entries[state]
        return Int(entry.base) + bits.read(Int(entry.bits))
    }

    /// 只有一个符号的表。
    init(repeating symbol: UInt8) {
        accuracy = 0
        entries = [Entry(symbol: symbol)]
    }

    /// counts 之和（-1 按 1 算）必须等于 1 << accuracy。
    init(accuracy: Int, counts: [Int]) {
        self.accuracy = accuracy
        let size = 1 << accuracy
        entries = [Entry](repeating: Entry(), count: size)
        var next = counts.map { max($0, 1) }
        var high = size - 1
        for (symbol, count) in counts.enumerated() where count == -1 {
            entries[high].symbol = UInt8(symbol)
            high -= 1
        }
        let step = size >> 1 + size >> 3 + 3
        var position = 0
        for (symbol, count) in counts.enumerated() where count > 0 {
            for _ in 0..<count {
                entries[position].symbol = UInt8(symbol)
                repeat { position = (position + step) & (size - 1) } while position > high
            }
        }
        for index in 0..<size {
            let symbol = Int(entries[index].symbol)
            let state = next[symbol]
            next[symbol] += 1
            let bits = accuracy - (Int.bitWidth - 1 - state.leadingZeroBitCount)
            entries[index].bits = UInt8(bits)
            entries[index].base = UInt16(state << bits - size)
        }
    }

    init(_ data: UnsafeRawBufferPointer, position: inout Int, end: Int, maxAccuracy: Int, maxSymbol: Int) throws {
        var cursor = position * 8
        // 读过头时补 0；最后检查有没有越过 end。
        func peek(_ width: Int) -> Int {
            var value = 0
            for offset in 0..<4 where cursor >> 3 + offset < end {
                value |= Int(data[cursor >> 3 + offset]) << (8 * offset)
            }
            return value >> (cursor & 7) & (1 << width - 1)
        }

        let accuracy = peek(4) + 5
        cursor += 4
        guard accuracy <= maxAccuracy else { throw ZstdDecoder.Failure.corrupted }
        var remaining = 1 << accuracy
        var counts: [Int] = []
        while remaining > 0 {
            guard counts.count <= maxSymbol, cursor <= end * 8 else { throw ZstdDecoder.Failure.corrupted }
            let width = Int.bitWidth - (remaining + 1).leadingZeroBitCount
            var value = peek(width)
            let mask = 1 << (width - 1) - 1
            let threshold = 1 << width - 1 - (remaining + 1)
            if value & mask < threshold {
                value &= mask
                cursor += width - 1
            } else {
                if value > mask { value -= threshold }
                cursor += width
            }
            let count = value - 1
            remaining -= abs(count)
            counts.append(count)
            guard count == 0 else { continue }
            while true {
                let zeros = peek(2)
                cursor += 2
                counts.append(contentsOf: repeatElement(0, count: zeros))
                guard counts.count <= maxSymbol + 1, cursor <= end * 8 else { throw ZstdDecoder.Failure.corrupted }
                if zeros < 3 { break }
            }
        }
        position = (cursor + 7) / 8
        guard remaining == 0, position <= end, counts.count <= maxSymbol + 1 else { throw ZstdDecoder.Failure.corrupted }
        self.init(accuracy: accuracy, counts: counts)
    }
}

// MARK: - Huffman

private struct HuffmanTable {
    private struct Entry {
        var symbol: UInt8 = 0
        var bits: UInt8 = 0
    }

    private let maxBits: Int
    private var entries: [Entry]

    init(_ data: UnsafeRawBufferPointer, position: inout Int, end: Int) throws {
        guard position < end else { throw ZstdDecoder.Failure.corrupted }
        let header = Int(data[position])
        position += 1
        var weights: [Int] = []
        if header >= 128 {
            let total = header - 127
            guard position + (total + 1) / 2 <= end else { throw ZstdDecoder.Failure.corrupted }
            for index in 0..<total {
                let byte = Int(data[position + index / 2])
                weights.append(index % 2 == 0 ? byte >> 4 : byte & 15)
            }
            position += (total + 1) / 2
        } else {
            let stop = position + header
            guard stop <= end else { throw ZstdDecoder.Failure.corrupted }
            let table = try FSETable(data, position: &position, end: stop, maxAccuracy: 6, maxSymbol: 255)
            var bits = try ReverseBits(data, from: position, to: stop)
            var states = (bits.read(table.accuracy), bits.read(table.accuracy))
            guard bits.remaining >= 0 else { throw ZstdDecoder.Failure.corrupted }
            // 两个状态交替输出；位流用尽时另一个状态还有最后一个符号。
            while true {
                guard weights.count < 255 else { throw ZstdDecoder.Failure.corrupted }
                weights.append(Int(table[states.0].symbol))
                let following = table.next(states.0, &bits)
                if bits.remaining < 0 {
                    weights.append(Int(table[states.1].symbol))
                    break
                }
                states = (states.1, following)
            }
            position = stop
        }

        // 最后一个符号的权重不存，由「总和补到 2 的幂」推出。
        guard weights.count <= 255, weights.allSatisfy({ $0 <= 12 }) else { throw ZstdDecoder.Failure.corrupted }
        let sum = weights.reduce(0) { $0 + ($1 > 0 ? 1 << ($1 - 1) : 0) }
        guard sum > 0 else { throw ZstdDecoder.Failure.corrupted }
        maxBits = Int.bitWidth - sum.leadingZeroBitCount
        let left = 1 << maxBits - sum
        guard maxBits <= 11, left & (left - 1) == 0 else { throw ZstdDecoder.Failure.corrupted }
        weights.append(left.trailingZeroBitCount + 1)

        entries = []
        entries.reserveCapacity(1 << maxBits)
        for weight in 1...maxBits {
            for (symbol, value) in weights.enumerated() where value == weight {
                entries.append(contentsOf: repeatElement(
                    Entry(symbol: UInt8(symbol), bits: UInt8(maxBits + 1 - weight)), count: 1 << (weight - 1)))
            }
        }
        guard entries.count == 1 << maxBits else { throw ZstdDecoder.Failure.corrupted }
    }

    func decode(_ data: UnsafeRawBufferPointer, from start: Int, to end: Int,
                into target: UnsafeMutablePointer<UInt8>, count: Int) throws {
        var bits = try ReverseBits(data, from: start, to: end)
        entries.withUnsafeBufferPointer { table in
            for index in 0..<count {
                let entry = table[bits.peek(maxBits)]
                target[index] = entry.symbol
                bits.skip(Int(entry.bits))
            }
        }
        guard bits.remaining == 0 else { throw ZstdDecoder.Failure.corrupted }
    }
}

// MARK: - XXH64

/// 帧校验和用的 XXH64（seed 0），可分块累加。
struct XXHash64 {
    private static let p1: UInt64 = 0x9E37_79B1_85EB_CA87
    private static let p2: UInt64 = 0xC2B2_AE3D_27D4_EB4F
    private static let p3: UInt64 = 0x1656_67B1_9E37_79F9
    private static let p4: UInt64 = 0x85EB_CA77_C2B2_AE63
    private static let p5: UInt64 = 0x27D4_EB2F_1656_67C5

    private var lanes = (p1 &+ p2, p2, UInt64(0), 0 &- p1)
    private var total: UInt64 = 0
    private var pending: [UInt8] = []

    mutating func update(_ data: UnsafeRawBufferPointer) {
        total += UInt64(data.count)
        var position = 0
        if !pending.isEmpty {
            position = min(32 - pending.count, data.count)
            pending.append(contentsOf: data[0..<position])
            guard pending.count == 32 else { return }
            pending.withUnsafeBytes { Self.stripe($0, at: 0, &lanes) }
            pending.removeAll(keepingCapacity: true)
        }
        while position + 32 <= data.count {
            Self.stripe(data, at: position, &lanes)
            position += 32
        }
        pending.append(contentsOf: data[position...])
    }

    func digest() -> UInt64 {
        var hash: UInt64
        if total >= 32 {
            hash = Self.rotate(lanes.0, 1) &+ Self.rotate(lanes.1, 7) &+ Self.rotate(lanes.2, 12) &+ Self.rotate(lanes.3, 18)
            for lane in [lanes.0, lanes.1, lanes.2, lanes.3] {
                hash = (hash ^ Self.round(0, lane)) &* Self.p1 &+ Self.p4
            }
        } else {
            hash = Self.p5
        }
        hash &+= total
        pending.withUnsafeBytes { tail in
            var position = 0
            while position + 8 <= tail.count {
                hash = Self.rotate(hash ^ Self.round(0, Self.word(tail, position)), 27) &* Self.p1 &+ Self.p4
                position += 8
            }
            if position + 4 <= tail.count {
                let value = UInt64(tail.loadUnaligned(fromByteOffset: position, as: UInt32.self).littleEndian)
                hash = Self.rotate(hash ^ value &* Self.p1, 23) &* Self.p2 &+ Self.p3
                position += 4
            }
            while position < tail.count {
                hash = Self.rotate(hash ^ UInt64(tail[position]) &* Self.p5, 11) &* Self.p1
                position += 1
            }
        }
        hash = (hash ^ hash >> 33) &* Self.p2
        hash = (hash ^ hash >> 29) &* Self.p3
        return hash ^ hash >> 32
    }

    @inline(__always)
    private static func stripe(_ data: UnsafeRawBufferPointer, at position: Int, _ lanes: inout (UInt64, UInt64, UInt64, UInt64)) {
        lanes.0 = round(lanes.0, word(data, position))
        lanes.1 = round(lanes.1, word(data, position + 8))
        lanes.2 = round(lanes.2, word(data, position + 16))
        lanes.3 = round(lanes.3, word(data, position + 24))
    }

    @inline(__always)
    private static func word(_ data: UnsafeRawBufferPointer, _ position: Int) -> UInt64 {
        data.loadUnaligned(fromByteOffset: position, as: UInt64.self).littleEndian
    }

    @inline(__always)
    private static func round(_ lane: UInt64, _ value: UInt64) -> UInt64 {
        rotate(lane &+ value &* p2, 31) &* p1
    }

    @inline(__always)
    private static func rotate(_ value: UInt64, _ bits: UInt64) -> UInt64 {
        value << bits | value >> (64 - bits)
    }
}
