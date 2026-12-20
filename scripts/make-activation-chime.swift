import Foundation
// Futuristic activation chime: two rising glide notes + airy shimmer, 44.1 kHz mono 16-bit WAV.
let sr = 44100.0, dur = 0.45, n = Int(sr * dur)
var s = [Double](repeating: 0, count: n)
func note(start: Double, f0: Double, f1: Double, len: Double, amp: Double) {
  var ph = 0.0, ph2 = 0.0
  let a = Int(start * sr), m = Int(len * sr)
  for i in 0..<m where a + i < n {
    let t = Double(i) / sr, u = t / len
    let f = f0 * pow(f1 / f0, min(1, u * 4))          // quick upward glide, then hold
    ph += 2 * .pi * f / sr; ph2 += 2 * .pi * f * 2.005 / sr
    let att = min(1, t / 0.006), env = att * exp(-t * 9)
    s[a + i] += amp * env * (sin(ph) + 0.35 * sin(ph2) + 0.12 * sin(3 * ph))
  }
}
note(start: 0.00, f0: 660, f1: 880, len: 0.30, amp: 0.30)
note(start: 0.075, f0: 990, f1: 1320, len: 0.37, amp: 0.26)
// shimmer: high partials with slow tremolo
for i in 0..<n {
  let t = Double(i) / sr
  let env = min(1, t / 0.05) * exp(-t * 7)
  s[i] += 0.05 * env * (sin(2 * .pi * 2640 * t) * (0.6 + 0.4 * sin(2 * .pi * 28 * t)) + 0.6 * sin(2 * .pi * 3960 * t))
}
// simple feedback echo for a spacey tail
let d = Int(0.09 * sr); for i in d..<n { s[i] += 0.28 * s[i - d] }
let peak = s.map(abs).max()!; let g = 0.7 / peak
// fade last 30 ms
let fade = Int(0.03 * sr); for i in 0..<fade { s[n - 1 - i] *= Double(i) / Double(fade) }
var pcm = Data()
func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) } }
pcm.append("RIFF".data(using: .ascii)!); le(UInt32(36 + n * 2)); pcm.append("WAVEfmt ".data(using: .ascii)!)
le(UInt32(16)); le(UInt16(1)); le(UInt16(1)); le(UInt32(44100)); le(UInt32(88200)); le(UInt16(2)); le(UInt16(16))
pcm.append("data".data(using: .ascii)!); le(UInt32(n * 2))
for v in s { le(Int16(max(-32767, min(32767, v * g * 32767)))) }
try! pcm.write(to: URL(fileURLWithPath: CommandLine.arguments[1])); print("ok", n)
