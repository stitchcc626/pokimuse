import Foundation

/// SHA-256 (FIPS 180-4) in plain Swift so the backup format checks itself the same way on every
/// platform the tests run on, without depending on a crypto framework being linked.
enum BackupSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private static func rotr(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value >> count) | (value << (32 - count))
    }

    /// SHA-256 fed a piece at a time, so a large file can be hashed from a read loop without
    /// holding the whole file (or a byte copy of it) in memory. One hasher is good for one message:
    /// `finalize()` ends it.
    struct Hasher {
        private var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        private var pending: [UInt8] = []
        private var total: UInt64 = 0
        private var w = [UInt32](repeating: 0, count: 64)

        mutating func update(_ data: Data) {
            total &+= UInt64(data.count)
            data.withUnsafeBytes { raw in
                var index = 0
                let count = raw.count
                if !pending.isEmpty {
                    let take = min(64 - pending.count, count)
                    pending.append(contentsOf: UnsafeRawBufferPointer(rebasing: raw[0..<take]))
                    index += take
                    if pending.count == 64 {
                        let block = pending
                        compress(block)
                        pending.removeAll(keepingCapacity: true)
                    }
                }
                while index + 64 <= count {
                    compress(raw, at: index)
                    index += 64
                }
                if index < count { pending.append(contentsOf: UnsafeRawBufferPointer(rebasing: raw[index..<count])) }
            }
        }

        mutating func finalize() -> [UInt8] {
            let bitLength = total &* 8
            pending.append(0x80)
            while pending.count % 64 != 56 { pending.append(0) }
            for shift in stride(from: 56, through: 0, by: -8) {
                pending.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
            }
            var offset = 0
            while offset < pending.count {
                let block = pending
                compress(block, at: offset)
                offset += 64
            }
            pending.removeAll()
            var out: [UInt8] = []
            out.reserveCapacity(32)
            for value in state {
                out.append(UInt8(truncatingIfNeeded: value >> 24))
                out.append(UInt8(truncatingIfNeeded: value >> 16))
                out.append(UInt8(truncatingIfNeeded: value >> 8))
                out.append(UInt8(truncatingIfNeeded: value))
            }
            return out
        }

        mutating func finalizeHex() -> String { finalize().map { String(format: "%02x", $0) }.joined() }

        private mutating func compress<C: RandomAccessCollection>(_ block: C, at offset: Int = 0) where C.Element == UInt8, C.Index == Int {
            var j = offset
            for i in 0..<16 {
                w[i] = (UInt32(block[j]) << 24) | (UInt32(block[j + 1]) << 16) | (UInt32(block[j + 2]) << 8) | UInt32(block[j + 3])
                j += 4
            }
            for i in 16..<64 {
                let s0 = BackupSHA256.rotr(w[i - 15], 7) ^ BackupSHA256.rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = BackupSHA256.rotr(w[i - 2], 17) ^ BackupSHA256.rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4], f = state[5], g = state[6], hh = state[7]
            for i in 0..<64 {
                let s1 = BackupSHA256.rotr(e, 6) ^ BackupSHA256.rotr(e, 11) ^ BackupSHA256.rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ ch &+ BackupSHA256.k[i] &+ w[i]
                let s0 = BackupSHA256.rotr(a, 2) ^ BackupSHA256.rotr(a, 13) ^ BackupSHA256.rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ temp1; d = c; c = b; b = a; a = temp1 &+ temp2
            }
            state[0] = state[0] &+ a; state[1] = state[1] &+ b; state[2] = state[2] &+ c; state[3] = state[3] &+ d
            state[4] = state[4] &+ e; state[5] = state[5] &+ f; state[6] = state[6] &+ g; state[7] = state[7] &+ hh
        }
    }

    static func digest(_ data: Data) -> [UInt8] {
        var hasher = Hasher()
        hasher.update(data)
        return hasher.finalize()
    }

    static func hex(_ data: Data) -> String { digest(data).map { String(format: "%02x", $0) }.joined() }

    static func hex(_ string: String) -> String { hex(Data(string.utf8)) }
}