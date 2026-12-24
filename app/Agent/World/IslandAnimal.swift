import SwiftUI

/// The animal in the welcome, and in the island as the welcome ends. Another one conforms to
/// WelcomeSimulation (IslandSimulation.swift), which lists what the welcome asks of it.
typealias WelcomeSim = IslandPixelWrenSim

/// An animal the thinking island can open onto, and the one at home in a new thread: its simulation moves it, and its shader draws the
/// field the simulation hands over.
struct IslandAnimal: Identifiable, Sendable {
    /// What's stored, so it never changes.
    let id: String
    /// What a person calls it.
    let name: String
    /// One short line of what it does, for VoiceOver.
    let shows: String
    let simulation: any IslandSimulation.Type
    /// The shader's function in the app's Metal library.
    let shader: String
    /// Where it lives, for the window in a new thread.
    let home: AnimalSpot

    static let wren = IslandAnimal(id: "wren", name: "Wren", shows: "Flies through a dark wood, then sings on a twig",
                                    simulation: IslandPixelWrenSim.self, shader: "islandPixelWren",
                                    home: AnimalSpot(place: .wood, column: 77, row: 61, across: 0.42, below: 34, above: 28))
    /// The app's own: the one a new phone starts with, until the person picks another.
    static let own = wren
    /// The welcome's, found by its simulation.
    static let welcome = all.first { $0.simulation == WelcomeSim.self } ?? own
    static let all = [
        wren,
        IslandAnimal(id: "crow", name: "Crow", shows: "Flies through the stars, then lands on the moon",
                     simulation: IslandPixelCrowSim.self, shader: "islandPixelCrow",
                     home: AnimalSpot(place: .clouds, column: 70, row: 67, below: 24, above: 40)),
        IslandAnimal(id: "whale", name: "Whale", shows: "Sings in the deep, then leaps out of the water",
                     simulation: IslandPixelWhaleSim.self, shader: "islandPixelWhale",
                     home: AnimalSpot(place: .sea, column: 71, row: 66, below: 20, above: 40)),
        IslandAnimal(id: "dolphin", name: "Dolphin", shows: "Swims through dark water, then brings up a pearl",
                     simulation: IslandPixelDolphinSim.self, shader: "islandPixelDolphin",
                     home: AnimalSpot(place: .lagoon, column: 70, row: 60, below: 22, above: 36)),
        IslandAnimal(id: "wolf", name: "Wolf", shows: "Follows tracks through the snow, then howls",
                     simulation: IslandPixelWolfSim.self, shader: "islandPixelWolf",
                     home: AnimalSpot(place: .snow, column: 61, row: 66, across: 0.42, below: 16, above: 42)),
        IslandAnimal(id: "lion", name: "Lion", shows: "Runs across the grassland, then sits and looks out",
                     simulation: IslandPixelLionSim.self, shader: "islandPixelLion",
                     home: AnimalSpot(place: .plain, column: 77, row: 67, across: 0.5, below: 16, above: 43)),
        IslandAnimal(id: "bat", name: "Bat", shows: "Goes from flower to flower, then hangs from a branch",
                     simulation: IslandPixelBatSim.self, shader: "islandPixelBat",
                     home: AnimalSpot(place: .canopy, column: 62, row: 39, across: 0.42, below: 52, above: 14)),
        IslandAnimal(id: "corgi", name: "Corgi", shows: "Bounds through dandelions, then flops down in the seeds",
                     simulation: IslandPixelCorgiSim.self, shader: "islandPixelCorgi",
                     home: AnimalSpot(place: .meadow, column: 76, row: 68, across: 0.52, below: 13, above: 38)),
    ]

    /// What a drawing goes in. The island's black; the welcome, where no island cuts the animal and the
    /// wren's motes run on past the frame; or its home, where it's drawn alone and the black is clear.
    enum Setting: Float, Sendable { case island = 0, welcome = 1, home = 2 }

    /// Where the person's pick is stored, by id.
    static let key = "islandAnimal"

    /// The animal with this id, or the app's own when there's none.
    static func named(_ id: String) -> IslandAnimal { all.first { $0.id == id } ?? own }

    /// One art pixel in the island, points: four pixels of a 3x screen, the same for every animal.
    static let art: CGFloat = 4 / 3
    /// How far past the real island's bottom edge the black holds solid, and how far below that it
    /// eases into the scene, points.
    static let hold: CGFloat = 2
    static let fade: CGFloat = 10

    /// `solid`: how far down from the frame's top the black holds. `origin` and `art`: where the
    /// frame's top left corner is drawn, and how big its pixels are. `setting`: what's round it.
    func drawing(field: [Float], sky: WorldSky, solid: CGFloat, origin: CGPoint = .zero,
                 art: CGFloat = IslandAnimal.art, setting: Setting = .island) -> Shader {
        Shader(function: ShaderFunction(library: .default, name: shader), arguments: [
            .float4(Float(sky.elevation), sky.morning ? -1 : 1, sky.morning ? 1 : 0, 0),
            .float4(Float(sky.moonCycle), Float(sky.moonAltitude), sky.moonRising ? -1 : 1, sky.south ? 1 : 0),
            .float4(Float(solid), Float(Self.fade), 0, 1),
            .float4(Float(origin.x), Float(origin.y), Float(art), setting.rawValue),
            .floatArray(field),
        ])
    }
}
