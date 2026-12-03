package lanchat

// FIPS 180-4 SHA-256. UInt32 additions in the compression function are modulo 2^32.
private let roundConstants: Array<UInt32> = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
]

private func rotateRight(x: UInt32, n: Int64): UInt32 { (x >> n) | (x << (32 - n)) }

@OverflowWrapping
func sha256(input: Array<Byte>): Array<Byte> {
    let padded = Array<Byte>(((input.size + 9 + 63) / 64) * 64, repeat: 0)
    input.copyTo(padded)
    padded[input.size] = 0x80
    for (i in 0..8) { padded[padded.size - 1 - i] = UInt8(UInt64(input.size * 8) >> (8 * i)) }
    let hash: Array<UInt32> = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
    let words = Array<UInt32>(64, repeat: 0)
    for (block in 0..padded.size : 64) {
        for (i in 0..16) {
            let j = block + i * 4
            words[i] = (UInt32(padded[j]) << 24) | (UInt32(padded[j+1]) << 16) |
                (UInt32(padded[j+2]) << 8) | UInt32(padded[j+3])
        }
        for (i in 16..64) {
            let x = words[i-15]
            let y = words[i-2]
            let s0 = rotateRight(x, 7) ^ rotateRight(x, 18) ^ (x >> 3)
            let s1 = rotateRight(y, 17) ^ rotateRight(y, 19) ^ (y >> 10)
            words[i] = words[i-16] + s0 + words[i-7] + s1
        }
        let state = hash.clone()
        for (i in 0..64) {
            let a = state[0]
            let e = state[4]
            let sum1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
            let choose = (e & state[5]) ^ ((!e) & state[6])
            let t1 = state[7] + sum1 + choose + roundConstants[i] + words[i]
            let sum0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
            let majority = (a & state[1]) ^ (a & state[2]) ^ (state[1] & state[2])
            for (j in 7..0 : -1) { state[j] = state[j-1] }
            state[4] += t1
            state[0] = t1 + sum0 + majority
        }
        for (i in 0..8) { hash[i] += state[i] }
    }
    return Array<Byte>(32, { i => UInt8(hash[i / 4] >> (24 - 8 * (i % 4))) })
}
