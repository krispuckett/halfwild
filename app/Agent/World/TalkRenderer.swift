import Metal
import simd

/// Draws an animal's field with its TALK_SCENE (TalkKit.h) into a small picture, one pixel to an
/// art pixel. A frame costs the processor one copy of the field, and the graphics chip one pass
/// over a few tens of thousands of pixels. One frame at a time, from one thread.
final class TalkRenderer: @unchecked Sendable {
    /// What a frame needs besides the field. TalkKit.h's TalkNumbers, field for field.
    struct Numbers {
        var sun: SIMD4<Float>
        var moon: SIMD4<Float>
        var size = SIMD2<Float>.zero
        var top: Float = 0
        var opened: Float = 0
        var closed: Float = 0
        var edge: Float = 0
        var count: Int32 = 0
    }

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    /// The field's copies, one for each frame that can be on its way to the screen.
    private var fields: [(any MTLBuffer)?] = [nil, nil, nil]
    private var turn = 0

    /// `shader`: the animal's own (IslandAnimal.shader). Its TALK_SCENE has the same name with Talk after it.
    init?(device: any MTLDevice, library: any MTLLibrary, shader: String) {
        guard let queue = device.makeCommandQueue(), let vertex = library.makeFunction(name: "talkSceneVertex"),
              let fragment = library.makeFunction(name: shader + "Talk"),
              let animal = library.makeFunction(name: shader) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        // SwiftUI's kind of shader, called from this one, has to be linked in by name.
        let linked = MTLLinkedFunctions()
        linked.privateFunctions = [animal]
        descriptor.fragmentLinkedFunctions = linked
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    /// `finish` gets the commands once the scene is in them, to present or to wait on.
    func draw(_ field: [Float], _ numbers: Numbers, into target: any MTLTexture, finish: (any MTLCommandBuffer) -> Void) {
        let bytes = field.count * MemoryLayout<Float>.stride
        turn = (turn + 1) % fields.count
        if fields[turn] == nil || fields[turn]!.length < bytes {
            fields[turn] = device.makeBuffer(length: bytes, options: .storageModeShared)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard bytes > 0, let buffer = fields[turn], let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        field.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        var numbers = numbers
        numbers.size = SIMD2(Float(target.width), Float(target.height))
        numbers.count = Int32(field.count)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&numbers, length: MemoryLayout<Numbers>.stride, index: 0)
        encoder.setFragmentBuffer(buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        finish(commands)
        commands.commit()
    }
}
