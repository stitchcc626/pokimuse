import Foundation

/// A small raw DEFLATE (RFC 1951) decoder used for ZIP entries. It is deliberately bounded: the
/// caller says how many bytes the entry is declared to hold, and decoding stops with an error as
/// soon as the output would exceed that size, so a lying archive cannot expand without limit.
enum PluginInflate {
    enum Failure: Error {
        case truncated
        case invalidBlockType
        case invalidStoredBlock
        case invalidTree
        case invalidCode
        case distanceTooFar
        case outputTooLarge
        case sizeMismatch
    }

    private struct Bits {
        let bytes: [UInt8]
        var position = 0
        var bitBuffer: UInt32 = 0
        var bitCount = 0

        init(_ data: Data) { bytes = [UInt8](data) }

        mutating func bit() throws -> Int {
            if bitCount == 0 {
                guard position < bytes.count else { throw Failure.truncated }
                bitBuffer = UInt32(bytes[position])
                position += 1
                bitCount = 8
            }
            let value = Int(bitBuffer & 1)
            bitBuffer >>= 1
            bitCount -= 1
            return value
        }

        mutating func bits(_ count: Int) throws -> Int {
            var value = 0
            for index in 0..<count { value |= try bit() << index }
            return value
        }

        /// Drops the rest of the current byte, for stored blocks.
        mutating func alignToByte() {
            bitBuffer = 0
            bitCount = 0
        }

        mutating func byte() throws -> UInt8 {
            guard position < bytes.count else { throw Failure.truncated }
            let value = bytes[position]
            position += 1
            return value
        }
    }

    /// Canonical Huffman tree, decoded the way zlib's `puff` does: one bit at a time, comparing the
    /// accumulated code against each length's first code.
    private struct Huffman {
        let counts: [Int]
        let symbols: [Int]
        let maxBits: Int

        static func build(_ lengths: [Int]) throws -> Huffman {
            let maxBits = lengths.max() ?? 0
            guard maxBits <= 15 else { throw Failure.invalidTree }
            var counts = [Int](repeating: 0, count: maxBits + 1)
            for length in lengths where length > 0 { counts[length] += 1 }
            var offsets = [Int](repeating: 0, count: maxBits + 1)
            var total = 0
            for length in 0...maxBits {
                offsets[length] = total
                total += counts[length]
            }
            var next = offsets
            var symbols = [Int](repeating: 0, count: total)
            for (symbol, length) in lengths.enumerated() where length > 0 {
                symbols[next[length]] = symbol
                next[length] += 1
            }
            if maxBits > 0 {
                var left = 1
                for length in 1...maxBits {
                    left <<= 1
                    left -= counts[length]
                    guard left >= 0 else { throw Failure.invalidTree }
                }
            }
            return Huffman(counts: counts, symbols: symbols, maxBits: maxBits)
        }

        func decode(_ reader: inout Bits) throws -> Int {
            guard maxBits > 0 else { throw Failure.invalidCode }
            var code = 0
            var first = 0
            var index = 0
            for length in 1...maxBits {
                code |= try reader.bit()
                let count = counts[length]
                if code - count < first {
                    let symbol = index + (code - first)
                    guard symbol >= 0, symbol < symbols.count else { throw Failure.invalidCode }
                    return symbols[symbol]
                }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw Failure.invalidCode
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// Decodes a raw DEFLATE stream that must produce exactly `expectedSize` bytes. `limit` caps
    /// the output (and the work) even when a caller passes a larger expected size.
    static func inflate(_ data: Data, expectedSize: Int, limit: Int? = nil) throws -> Data {
        guard expectedSize >= 0 else { throw Failure.sizeMismatch }
        guard expectedSize <= (limit ?? expectedSize) else { throw Failure.outputTooLarge }
        let cap = expectedSize
        var output: [UInt8] = []
        output.reserveCapacity(min(cap, 64 * 1024))
        var reader = Bits(data)
        var finalBlock = false
        while !finalBlock {
            finalBlock = try reader.bit() == 1
            let type = try reader.bits(2)
            switch type {
            case 0:
                reader.alignToByte()
                let length = Int(try reader.byte()) | (Int(try reader.byte()) << 8)
                let complement = Int(try reader.byte()) | (Int(try reader.byte()) << 8)
                guard length == (~complement & 0xFFFF) else { throw Failure.invalidStoredBlock }
                guard output.count + length <= cap else { throw Failure.outputTooLarge }
                for _ in 0..<length { output.append(try reader.byte()) }
            case 1:
                let (literal, distance) = try fixedTrees()
                try decodeBlock(&reader, &output, literal: literal, distance: distance, cap: cap)
            case 2:
                let (literal, distance) = try dynamicTrees(&reader)
                try decodeBlock(&reader, &output, literal: literal, distance: distance, cap: cap)
            default:
                throw Failure.invalidBlockType
            }
        }
        guard output.count == expectedSize else { throw Failure.sizeMismatch }
        return Data(output)
    }

    private static func fixedTrees() throws -> (Huffman, Huffman) {
        var literalLengths = [Int](repeating: 0, count: 288)
        for symbol in 0..<288 {
            if symbol <= 143 { literalLengths[symbol] = 8 }
            else if symbol <= 255 { literalLengths[symbol] = 9 }
            else if symbol <= 279 { literalLengths[symbol] = 7 }
            else { literalLengths[symbol] = 8 }
        }
        let distanceLengths = [Int](repeating: 5, count: 32)
        return (try Huffman.build(literalLengths), try Huffman.build(distanceLengths))
    }

    private static func dynamicTrees(_ reader: inout Bits) throws -> (Huffman, Huffman) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw Failure.invalidTree }
        var codeLengthLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount { codeLengthLengths[codeLengthOrder[index]] = try reader.bits(3) }
        let codeLengthTree = try Huffman.build(codeLengthLengths)
        let total = literalCount + distanceCount
        var lengths: [Int] = []
        lengths.reserveCapacity(total)
        while lengths.count < total {
            let symbol = try codeLengthTree.decode(&reader)
            switch symbol {
            case 0..<16:
                lengths.append(symbol)
            case 16:
                guard let last = lengths.last else { throw Failure.invalidTree }
                let repeatCount = 3 + (try reader.bits(2))
                guard lengths.count + repeatCount <= total else { throw Failure.invalidTree }
                lengths.append(contentsOf: repeatElement(last, count: repeatCount))
            case 17:
                let repeatCount = 3 + (try reader.bits(3))
                guard lengths.count + repeatCount <= total else { throw Failure.invalidTree }
                lengths.append(contentsOf: repeatElement(0, count: repeatCount))
            case 18:
                let repeatCount = 11 + (try reader.bits(7))
                guard lengths.count + repeatCount <= total else { throw Failure.invalidTree }
                lengths.append(contentsOf: repeatElement(0, count: repeatCount))
            default:
                throw Failure.invalidTree
            }
        }
        let literalLengths = Array(lengths[0..<literalCount])
        let distanceLengths = Array(lengths[literalCount..<total])
        guard literalLengths[256] != 0 else { throw Failure.invalidTree }
        return (try Huffman.build(literalLengths), try Huffman.build(distanceLengths))
    }

    private static func decodeBlock(_ reader: inout Bits, _ output: inout [UInt8], literal: Huffman, distance: Huffman, cap: Int) throws {
        while true {
            let symbol = try literal.decode(&reader)
            if symbol < 256 {
                guard output.count < cap else { throw Failure.outputTooLarge }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                guard symbol <= 285 else { throw Failure.invalidCode }
                let lengthIndex = symbol - 257
                let length = lengthBase[lengthIndex] + (try reader.bits(lengthExtra[lengthIndex]))
                let distanceSymbol = try distance.decode(&reader)
                guard distanceSymbol <= 29 else { throw Failure.invalidCode }
                let back = distanceBase[distanceSymbol] + (try reader.bits(distanceExtra[distanceSymbol]))
                guard back <= output.count else { throw Failure.distanceTooFar }
                guard output.count + length <= cap else { throw Failure.outputTooLarge }
                var source = output.count - back
                for _ in 0..<length {
                    output.append(output[source])
                    source += 1
                }
            }
        }
    }
}
