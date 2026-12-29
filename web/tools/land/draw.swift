// Draws every piece in all four lights, raw, for sheet.py: name, width, height, then the pixels.
import Foundation
import Metal
import simd
struct Q { var sun, moon: SIMD4<Float>; var size, at: SIMD2<Int32>; var place, piece, seed, step: Int32 }
let a = CommandLine.arguments, device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let pipe = try! device.makeComputePipelineState(function: device.makeLibrary(URL: URL(fileURLWithPath: a[1])).makeFunction(name: "piece")!)
// The same four as tools/record/main.swift.
let lights: [(String, SIMD4<Float>, SIMD4<Float>)] = [
    ("night", SIMD4(-32, 1, 0, 0), SIMD4(0.38, 24, 1, 0)), ("dawn", SIMD4(-2.5, -1, 1, 0), SIMD4(0.32, -10, 1, 0)),
    ("day", SIMD4(17, 1, 0, 0), SIMD4(0.32, -20, -1, 0)), ("dusk", SIMD4(1.2, 1, 0, 0), SIMD4(0.32, -10, -1, 0)),
]
let W: Int32 = 560
for place in 0..<8 { for (light, sun, moon) in lights { for piece in 0..<(place == 2 || place == 3 ? 6 : 5) {
    let strip = piece < 2, w = strip ? W : 96, h: Int32 = 64
    var q = Q(sun: sun, moon: moon, size: SIMD2(w, h), at: SIMD2(strip ? 0 : 48, 50), place: Int32(place), piece: Int32(piece), seed: 0, step: 0)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: Int(w), height: Int(h), mipmapped: false)
    d.usage = [.shaderWrite]
    let t = device.makeTexture(descriptor: d)!, b = queue.makeCommandBuffer()!, e = b.makeComputeCommandEncoder()!
    e.setComputePipelineState(pipe); e.setTexture(t, index: 0); e.setBytes(&q, length: MemoryLayout<Q>.stride, index: 0)
    e.dispatchThreads(MTLSize(width: Int(w), height: Int(h), depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    e.endEncoding(); b.commit(); b.waitUntilCompleted()
    var out = [UInt8](repeating: 0, count: Int(w * h) * 4)
    t.getBytes(&out, bytesPerRow: Int(w) * 4, from: MTLRegionMake2D(0, 0, Int(w), Int(h)), mipmapLevel: 0)
    try! Data(out).write(to: URL(fileURLWithPath: "\(a[2])/\(place)-\(light)-\(piece).raw"))
} } }
