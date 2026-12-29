// Draws one animal's Lock Screen card as the app does (CardFilms.swift, CardStage), one pixel to an art pixel, and
// writes it raw for pack.py. record.sh builds it with the app's own simulation and shaders, which it only reads.
//   record <metallib> <out folder> <fps> <the numbers from CardFilms.cuts and IslandAnimal.all, as record.sh lists them>
import Foundation
import Metal
import simd

let a = CommandLine.arguments, n = a[4...].map { Double($0)! }
let from = n[0], length = n[1], own = Int(n[2]), sink = Int(n[3]), near = n[4] > 0, land = n[5]
let place = Float(n[6]), column = Int(n[7]), row = Int(n[8]), below = Int(n[9]), above = Int(n[10]), across = n[11]
let fps = Double(a[3])!, art: Float = 4 / 3

// The card (CardFilm): 120 art pixels tall, here as wide as on a 402 point phone. The animal's own frame is 282.
let columns = 290, rows = 120, frame = 282, lap = 40
// The four lights, as CardFilms.sky holds them: the sun at 17 degrees at the most, the moon at 24.
let lights: [(name: String, sun: SIMD4<Float>, moon: SIMD4<Float>)] = [
    ("night", SIMD4(-32, 1, 0, 0), SIMD4(0.38, 24, 1, 0)), ("dawn", SIMD4(-2.5, -1, 1, 0), SIMD4(0.32, -10, 1, 0)),
    ("day", SIMD4(17, 1, 0, 0), SIMD4(0.32, -20, -1, 0)), ("dusk", SIMD4(1.2, 1, 0, 0), SIMD4(0.32, -10, -1, 0)),
]

struct P { var sun, moon, solid, place: SIMD4<Float>; var count: Int32 }
struct H { var sun, moon, from: SIMD4<Float>; var size: SIMD2<Float>; var step: Float }
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!
let library = try! device.makeLibrary(URL: URL(fileURLWithPath: a[1]))
func pipe(_ name: String) -> MTLComputePipelineState { try! device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
let animalPipe = pipe("animal"), homePipe = pipe("home")

func draw(_ pipe: MTLComputePipelineState, _ w: Int, _ h: Int, _ set: (MTLComputeCommandEncoder) -> Void) -> [UInt8] {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
    d.usage = [.shaderWrite]
    let t = device.makeTexture(descriptor: d)!, b = queue.makeCommandBuffer()!, e = b.makeComputeCommandEncoder()!
    e.setComputePipelineState(pipe); e.setTexture(t, index: 0); set(e)
    e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    e.endEncoding(); b.commit(); b.waitUntilCompleted()
    var out = [UInt8](repeating: 0, count: w * h * 4)
    t.getBytes(&out, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    return out
}
/// `setting`: 0 the island, 2 at home, 3 the card (IslandAnimal.Setting).
func animal(_ field: [Float], light: Int, down: Int, w: Int, h: Int, setting: Float, right: Int = 0) -> [UInt8] {
    let buffer = device.makeBuffer(bytes: field, length: field.count * 4, options: .storageModeShared)!
    var p = P(sun: lights[light].sun, moon: lights[light].moon, solid: SIMD4(-100, 10, 0, 1),
              place: SIMD4(Float(right), Float(down), 1, setting), count: Int32(field.count))
    return draw(animalPipe, w, h) { $0.setBytes(&p, length: MemoryLayout<P>.stride, index: 0); $0.setBuffer(buffer, offset: 0, index: 1) }
}
/// `part`: 0 all of it, 1 all but what's near, 2 only what's near.
func home(light: Int, x: Int, y: Int, part: Float, w: Int, h: Int) -> [UInt8] {
    var p = H(sun: lights[light].sun, moon: lights[light].moon, from: SIMD4(Float(x), Float(y), part, place), size: SIMD2(Float(w), Float(h)), step: 0)
    return draw(homePipe, w, h) { $0.setBytes(&p, length: MemoryLayout<H>.stride, index: 0) }
}
func points(_ w: Int, _ h: Int) -> SIMD2<Float> { SIMD2(Float(w), Float(h)) * art }
/// Where the settled animal is in a frame this wide (CardStage.stands).
func stands(_ w: Int) -> (middle: Int, foot: Int) {
    let b = animal(simType().settled(size: points(w, 69)), light: 2, down: 0, w: w, h: 69, setting: 0)
    var sum = 0, count = 0, foot = 0
    for p in 0..<w * 69 where Int(b[p * 4]) + Int(b[p * 4 + 1]) + Int(b[p * 4 + 2]) > 150 { sum += p % w; count += 1; foot = p / w }
    return (sum / max(count, 1), foot)
}
let here = stands(frame), there = stands(153)
let shift = here.middle - there.middle, lost = there.foot - here.foot
let spot = max(rows - below, min(above, rows)), down = spot - row - (own - 69) + lost

let out = URL(fileURLWithPath: a[2])
func file(_ name: String) -> FileHandle {
    let u = out.appending(path: name)
    FileManager.default.createFile(atPath: u.path, contents: nil)
    return try! FileHandle(forWritingTo: u)
}
let films = lights.map { file("film-" + $0.name) }
/// A fresh flight, its picture kept at each time. `landed`: when the answer comes.
func play(_ times: [Double], landed: Double?) {
    let sim = simType().init(size: points(frame, own)), rate = simType().rate
    var ticks = 0
    for time in times {
        while ticks < Int((time * rate).rounded()) {
            ticks += 1
            let t = Double(ticks) / rate
            sim.step(dt: Float(1 / rate), life: IslandLife(open: Float(t), landed: landed.map { t >= $0 ? Float(t - $0) : -1 } ?? -1))
        }
        for i in lights.indices { films[i].write(Data(animal(sim.field, light: i, down: down, w: columns, h: rows, setting: 3))) }
    }
}
// The loop, then a landing from each fifth of it, five seconds each.
let loop = Int((length * fps / 5).rounded()) * 5, landing = Int(5 * fps)
play((0..<loop).map { from + Double($0) * length / Double(loop) }, landed: nil)
for k in 0..<5 {
    let at = from + Double(k) * length / 5
    play((0..<landing).map { at + Double($0) / fps }, landed: at)
}
// Its home behind it: whole, or the still part and the land that goes by, wide enough to be joined end to end. Where it
// swims under the water, the water's line as it comes down.
let moves = land > 0, x = column + shift
for i in lights.indices {
    let f = file("home-" + lights[i].name)
    if sink > 0 {
        for s in Array(stride(from: sink, to: 0, by: -4)) + [0] {
            f.write(Data(home(light: i, x: x, y: spot - s, part: 0.9 * Float(s) / Float(sink), w: columns, h: rows)))
        }
    } else { f.write(Data(home(light: i, x: x, y: spot, part: moves ? 1 : 0, w: columns, h: rows))) }
    if moves { file("land-" + lights[i].name).write(Data(home(light: i, x: x, y: spot, part: near ? 2 : 1, w: frame + lap, h: rows))) }
    // The window in a new thread (AnimalHome): 128 by 117, the animal at rest.
    let w = 128, h = 117, ax = Int((Double(w) * across).rounded()), ay = max(h - below, min(above, h))
    var still = home(light: i, x: ax, y: ay, part: 0, w: w, h: h)
    let on = animal(simType().settled(size: points(153, 69)), light: i, down: ay - row, w: w, h: h, setting: 2, right: ax - column)
    for p in 0..<w * h where on[p * 4 + 3] > 0 {
        for c in 0..<3 { still[p * 4 + c] = UInt8(min(Int(on[p * 4 + c]) + Int(still[p * 4 + c]) * (255 - Int(on[p * 4 + 3])) / 255, 255)) }
    }
    file("rest-" + lights[i].name).write(Data(still))
}
let meta: [String: Any] = ["loop": loop, "landing": landing, "fps": fps, "columns": columns, "rows": rows, "length": length, "land": land,
                           "near": near, "sink": sink, "middle": here.middle]
try! JSONSerialization.data(withJSONObject: meta).write(to: out.appending(path: "meta.json"))
print("\(loop) frames of loop, 5 landings of \(landing), animal at \(here.middle), down \(down)")
