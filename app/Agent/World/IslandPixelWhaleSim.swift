import Foundation
import simd

/// Pixel whale's simulation: a humpback in the deep while the agent works. It opens one eye close
/// to us, slides past out of the dark, and searches by singing: each long call goes out as rings,
/// and the deep is seen only where a ring has just passed. Every step is one great slow act: it
/// rolls to show its belly, calls so low the whole deep answers, dives with its flukes standing,
/// winds a net of bubbles round a shoal. The answer brings it up: it breaches, falls back, settles,
/// and breathes out an arch of the hour's colors that hangs there. Everything here is in art pixels
/// (four of a 3x screen's), so what the shader draws stays on one grid.
///
/// While it swims it is put together from parts: one straight body whose columns go up and down in
/// whole pixels (`liftAt`), flukes on its end and a fin either side. So the stroke can run at any
/// speed and strength. Its acts are drawn frames, each with how long it is held and where it stands
/// (`Act`). Before an act the stroke is hurried to the place that act starts from, which is also its
/// wind-up, and after it the stroke goes on from where the act left it.
///
/// The field, constant length:
///   0       1 once made
///   1       the whale's frame (IslandPixelWhale.metal, wh_frames), or -1 for none
///   2, 3    its anchor: the middle of its body, whole
///   4       a small drawing of the eye over it, or -1; 5, 6 where that goes
///   7       the waterline's row, 0 for none
///   8       the fin it lifts out at rest, or -1
///   9-11    swimming: the near fin's frame, the far fin's, the flukes'
///   12      1 while it swims, put together from its parts
///   13      how much light it has, 0 to 1 in quarters
///   14      the first look: how far the light reaches from the eye, 0 for no look
///   15      1 while it is in front of everything; at the surface the spray comes over it
///   16, 17  the stage's left and top in the frame: 0 unless the frame isn't the island's size
///   18, 19  the light on its back: how far the water has slid by, and its clock
///   20      a glow along its edge, 0 to 1: a step came
///   21      the art pixel, points
///   22      1 while it goes up and out through the island's black, which it then fades into
///   24-111  swimming: how far up each column of the body is, from the tail's end to the snout
///   112...  the deep round it (PixelWhaleDeep), and then the deep's grid
final class IslandPixelWhaleSim: TalkSimulation {
    static let rate: Double = 120

    /// One art pixel, points: four pixels of a 3x screen, which every phone with an island has.
    static let art: Float = 4.0 / 3.0
    /// The stage: the island's frame in art pixels.
    static let columns = 153, rows = 69
    private static let liftsAt = 24, tail = -57, spine = 88
    static let deepAt = liftsAt + spine
    static let gridAt = deepAt + PixelWhaleDeep.size

    // BEGIN TIPS
    /// The whale's frames by name, the first of each run.
    enum Pose {
        static let body = 0, tail = 1, hard = 25, fin = 49, far = 61, row = 73, rowfar = 83, eyeOpen = 93
        static let eyeHalf = 94, eyeShut = 95, eyeAhead = 96, near = 97, lid = 98, back = 105, dive = 113, climb = 125
        static let up = 135, roll = 141, circle = 156, call = 172, breach = 181, settle = 193, rest = 196, lift = 199
        static let lookOpen = 208, lookHalf = 209, lookShut = 210, lookAhead = 211
    }
    /// The end of the near fin, from the frame's anchor (art pixels, y down). (0, 0) where a frame has none.
    static let near: [SIMD2<Float>] = [
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[-19.2,23],[-19.9,21.3],[-21.1,19.1],[-22.5,17.3],[-23.6,16.1],[-24.2,15.9],[-24.3,16.7],[-23.8,18.3],[-22.9,20.3],[-21.6,22.3],[-20.3,23.6],
        [-19.3,23.8],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[-16.1,22.4],[-9.9,21.3],[-3.7,21.7],[-8.7,25],[-18.1,23.7],[-25.4,16.2],[-28.3,10.4],[-28.6,9],[-27.5,12.3],[-24.5,17.4],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[-136.4,113.3],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[-115.7,86.3],[-98.5,62.8],[-84.1,45.8],
        [-71.9,35.1],[-60.9,28.8],[-50.7,25.2],[-41.9,23.3],[-34.7,22.2],[-51.6,25.1],[-37.8,24.1],[-27.3,21.2],[-23.3,19.6],[-19.8,11],[-10.4,2.8],[0.9,1.9],
        [0,0],[0,0],[0,0],[0,0],[0,0],[-63.8,57.4],[-53.9,48.3],[-46.4,40.4],[-40.8,34.2],[-35.8,30],[-30.1,27.7],[-27.5,25],
        [-24.3,23.5],[-22,22.8],[-20.4,22.5],[-40.5,23.5],[-25.5,23.2],[-7.1,23.6],[3.9,30],[15.9,37.4],[22.2,40.7],[-20.4,22.2],[-21.6,15.4],[-24.8,-1.2],
        [-26.3,-16],[-25.1,-21.4],[-23.8,-23.4],[-22.8,-23.8],[-21.9,-23.3],[-20.7,-21.4],[-18.7,-14.2],[0,0],[0,0],[-20.2,21.7],[-23.3,24.4],[-18.4,29.7],
        [-15.1,16.4],[-24.3,18],[-29,21.3],[-27.2,26.1],[-22,29.1],[-16.7,28.9],[-8.2,27.1],[3.4,25.9],[15.3,23.4],[26.7,13.8],[34.8,8.2],[36.9,8.9],
        [33.4,9.6],[24.4,11],[10.2,14.1],[-3.4,15.8],[-20.9,22.4],[-19.8,21.7],[-18.7,20.6],[-17.9,20],[-17.9,20.7],[-17.8,21.5],[-17.8,22.4],[-17.8,23.4],
        [-19.6,23],[-25.3,37.8],[-22.2,26.2],[-24,8.1],[-23.8,-10.9],[-16.5,-22.7],[-10.9,-26.7],[-7.3,-27.8],[-2,-29.4],[5,-35.6],[5.8,-33.6],[0.4,-24.6],
        [-9.5,-14.8],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[-22.2,14.2],[-22.4,5.6],[-22.1,-4.3],[-21,-12.8],[-20.4,-15.7],
        [-20.4,-16.6],[-21.7,-14.7],[-24.3,-6.5],[-24.7,8.1],[0,0],[0,0],[0,0],[0,0],
    ]
    /// The end of the far fin. (0, 0) where a frame has none.
    static let far: [SIMD2<Float>] = [
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[-9.4,22.7],[-8.4,22.4],[-8.1,21.1],[-8.8,19.2],[-10,17.3],[-11.5,15.8],[-12.8,15.2],[-13.6,15.5],[-13.8,16.6],[-13.3,18.4],[-12.3,20.4],
        [-10.8,22],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[1.1,27.3],
        [9,25.7],[15.1,25.3],[9.2,28.7],[-2.5,28.6],[-12.1,21.9],[-17.9,15.5],[-19.1,13.7],[-15.8,17.6],[-10.5,23],[0,0],[0,0],[0,0],
        [0,0],[-78.8,108.1],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[-65.9,81.6],[-57.1,58.8],[-50.6,42.5],
        [-45.1,32.5],[-39.5,26.8],[-33.6,23.8],[-28,22.2],[-23.1,21.3],[-40.3,23.6],[-25.6,22.5],[-14.1,19.4],[-11.9,18.3],[-10.5,10.4],[-1.3,2.6],[9.6,2],
        [0,0],[0,0],[0,0],[0,0],[0,0],[-56.5,56.9],[-45.4,47.5],[-36.9,39.3],[-30.8,33],[-25.3,28.7],[-19.4,26.3],[-16.7,23.8],
        [-13.4,22.2],[-11.2,21.6],[-9.6,21.2],[-29.1,22.1],[-12.8,21.5],[6.3,21.5],[15.2,28.5],[24.8,36.5],[29.3,40.2],[-7.9,25.2],[-9.4,30],[-15.2,30],
        [-22.1,24.5],[-24.6,22.2],[-25.8,19.6],[-26.6,16.7],[-27.2,13.6],[-27.8,8.7],[-28.1,-2.5],[-25.3,-17.7],[-22.3,-26.4],[-18.7,-24.7],[-16.1,-13.4],[-6.4,14.5],
        [-0.1,6.2],[14.5,5.7],[26.8,4.1],[34.8,1.5],[37.2,-1.3],[34.6,-3],[26.9,-4.3],[14.7,-5.3],[0.2,-4.1],[-14.5,4.9],[-26.6,10],[-34.5,9.4],
        [-37.3,8.6],[-34.5,7.3],[-27,5.4],[-14.7,5.7],[-10.7,21],[-8.3,20.1],[-5.9,18.7],[-4.6,18.1],[-5,18.8],[-5.3,19.7],[-6,20.7],[-6.8,21.8],
        [-9.1,21.5],[-13.7,40.9],[-5.9,32.4],[9.2,24.3],[27.4,15.8],[39.8,8.4],[44.9,7.3],[46.8,10.2],[44.9,19],[36,24.2],[18.9,29.3],[3.8,33.9],
        [-1.8,37.9],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
    ]
    /// The higher tip of the flukes. (0, 0) where a frame has none.
    static let fluke1: [SIMD2<Float>] = [
        [0,0],[-11.7,0.3],[-11.4,0.8],[-11.3,0.9],[-11.3,0.7],[-11.3,0],[-11.2,-1],[-11.1,-2.3],[-10.7,-3.8],[-10.2,-5.4],[-9.4,-6.8],[-8.6,-7.9],
        [-7.9,-8.9],[-7.4,-9.6],[-7.2,-10],[-7.4,-10.2],[-7.9,-10.1],[-8.7,-9.6],[-9.7,-8.8],[-10.6,-7.7],[-11.5,-6.4],[-12,-4.9],[-12.3,-3.3],[-12.2,-1.8],
        [-12,-0.6],[-10.9,2.6],[-10.5,3.2],[-10.4,3.4],[-10.5,3],[-10.8,2],[-11.1,0.6],[-11.1,-1.3],[-10.7,-3.5],[-9.9,-5.6],[-8.7,-7.5],[-7.4,-9],
        [-6.2,-10.1],[-5.4,-10.9],[-5.1,-11.5],[-5.4,-11.7],[-6.3,-11.6],[-7.6,-11],[-9.1,-10],[-10.5,-8.4],[-11.6,-6.5],[-12.4,-4.4],[-12.5,-2.2],[-12.1,-0.2],
        [-11.5,1.5],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[-376.8,-67.5],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[-302.3,-65.1],[-243.5,-51.9],[-201.7,-35.6],
        [-172,-19.4],[-146.6,-5.7],[-122.8,2.8],[-102.4,5.5],[-87,3.8],[-101.4,5.4],[-90,-2.2],[-75.4,-8.9],[-64,-10.2],[-53.3,-8.2],[-43,-8.3],[-31.1,-13.5],
        [-15.2,-16.1],[3.2,-12.5],[23.5,-14.1],[34.5,-14.8],[41.4,-12],[-90.2,88.1],[-89.1,74.3],[-90.3,56],[-84,43.1],[-78.3,39.5],[-71.8,39.3],[-68.1,32.1],
        [-70.4,16.2],[-69,-3.7],[-62.5,-12.5],[-82.7,-16.9],[-68.9,-16.1],[-62.4,-6.5],[-54.8,14.6],[-39.6,31.9],[-29.5,35],[-68.3,4],[-68,-3],[-66,-12.6],
        [-63.2,-19.6],[-60.4,-20.9],[-59.2,-19],[-58.8,-17.3],[-58.6,-16.2],[-58.3,-13.4],[-66.9,-8.7],[-65.1,-15],[-65.4,-14.2],[-65.1,-13.9],[-63.4,-15.1],[-63.3,-8.4],
        [-65,10.3],[-63.6,10.2],[-53.8,5],[-15.2,-3.7],[0,0],[41.3,10.8],[59.3,12.3],[68.5,-1],[67,-9.9],[56,-2.3],[53.7,0.5],[34.1,-6.9],
        [-14.6,-14.4],[-37.1,-17.5],[-35.6,-11.2],[-57.1,2.6],[-68.8,-1.7],[-68.1,-5.2],[-66,-12.4],[-63.9,-16.8],[-63.6,-16.6],[-64,-14.7],[-65.4,-11],[-67.3,-4.2],
        [-68.6,-0.4],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
    ]
    /// The lower one. (0, 0) where a frame has none.
    static let fluke2: [SIMD2<Float>] = [
        [0,0],[-2.4,9.6],[-2.6,9.4],[-3,9.1],[-3.6,8.5],[-4.4,7.6],[-5.1,6.5],[-5.6,5.2],[-6,3.9],[-6.2,2.6],[-6.3,1.5],[-6.3,0.5],
        [-6.2,-0.1],[-6.2,-0.3],[-6.2,-0.2],[-6.3,0.3],[-6.3,1.2],[-6.3,2.3],[-6.1,3.7],[-5.6,5.1],[-5,6.5],[-4.2,7.7],[-3.5,8.6],[-2.9,9.2],
        [-2.5,9.5],[-0.8,10.9],[-1,11],[-1.6,10.8],[-2.5,10.2],[-3.7,9.2],[-4.8,7.8],[-5.8,6],[-6.3,4.1],[-6.5,2.2],[-6.3,0.4],[-6,-1.1],
        [-5.7,-2.1],[-5.4,-2.6],[-5.4,-2.6],[-5.5,-2.1],[-5.8,-1.2],[-6,0.3],[-6,2.1],[-5.6,4.1],[-4.8,6.1],[-3.8,7.9],[-2.6,9.3],[-1.7,10.1],
        [-1,10.6],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[-365.8,-15.3],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[-300.9,-26.3],[-243.4,-21.7],[-198.5,-9.4],
        [-163.7,4.1],[-133.6,14.4],[-107.5,18.6],[-88.1,17.5],[-75.2,13.9],[-92.4,14.8],[-84.5,8.3],[-74.3,0.2],[-64.3,1.7],[-53.1,7.4],[-41.1,10.6],[-30.1,8.3],
        [-19.8,7],[-7.7,10.8],[3.2,3],[9.8,-4.2],[14.7,-6.7],[-75.1,88.2],[-74.8,77.7],[-79.3,64.8],[-76.2,52.9],[-68.3,48.2],[-57.5,44.7],[-53.7,35.8],
        [-59,23.9],[-64.7,6.8],[-62.5,-4],[-83.5,-8.8],[-70.3,-9],[-60.3,2.7],[-45.1,24.3],[-28,39],[-21.3,44.2],[-59.1,13.5],[-62,13.2],[-65.2,9.2],
        [-66.3,6.4],[-66.8,5.8],[-67.4,5],[-68.1,3.5],[-68.5,1],[-68.1,-2.8],[-59.1,-5.7],[-62.1,3.1],[-64,12.9],[-66,13],[-66.7,4.5],[-65.5,-7.1],
        [-62.5,15.7],[-53.6,14.5],[-37.5,5.7],[-37.2,1.1],[0,0],[15.7,18],[39.4,19.8],[54.9,8.7],[63,-0.5],[63.9,-1.2],[36.1,4],[11.5,-6.5],
        [12.2,-12.2],[-9.7,-15.7],[-58.2,-8.6],[-67,8.2],[-60.7,8.2],[-61.6,5.1],[-62.5,-2.2],[-62.5,-7.3],[-62.6,-7.3],[-62.8,-5.3],[-62.9,-1.1],[-62.2,6.1],
        [-60.9,9.6],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
    ]
    /// The blowhole: the breath, and the light of a call, start here. (0, 0) where a frame has none.
    static let blow: [SIMD2<Float>] = [
        [12.6,-6.9],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[29.2,-42.1],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[24.1,-34.8],[19.6,-28.3],[16,-23.1],
        [13.2,-19],[10.9,-15.8],[9.1,-13.1],[7.6,-11],[6.5,-9.4],[-21.6,-5.7],[-10.2,-7],[1.3,-6.9],[13.7,-4.4],[26,3.7],[33.8,15.9],[37.6,28.2],
        [40.8,43.2],[44,61],[45.3,66.6],[44.9,65.6],[45.9,66.2],[-50.7,16.7],[-41.8,7.2],[-31.8,0.1],[-21.4,-4.3],[-11.6,-6.1],[-3.2,-6.6],[2.8,-6.7],
        [7.7,-6.8],[10.7,-6.9],[12.6,-6.9],[-9,-6.3],[1.6,-7.2],[11.2,-8.3],[19.6,-6.8],[27.7,-3.3],[35.8,-0.2],[12.6,-6.9],[12.9,-6.7],[13.4,-5.9],
        [13.8,-4.1],[14,-1.8],[14,0],[14,1.5],[13.9,2.6],[13.8,4.1],[13.2,6.3],[12.3,6.7],[11.5,4.5],[11.2,0.2],[11.5,-4],[12.1,-6.4],
        [12,-7.1],[9.1,-7.8],[4.7,-8.2],[-0.4,-8.3],[-5.4,-8.1],[-9.6,-7.7],[-12.3,-7],[-13.2,-6.2],[-12.1,-5.7],[-9.8,-6.6],[-6.4,-7.4],[-1.6,-7.5],
        [3.4,-7.5],[8.1,-7.1],[11.9,-6.1],[13.2,-6.3],[12.6,-6.7],[13.3,-5.6],[13.9,-4.2],[14.2,-3.5],[13.8,-4.4],[13.4,-5.4],[12.8,-6.4],[12.1,-7.4],
        [12.5,-7],[-13.5,1.8],[-6.4,-7.7],[2.3,-16.2],[10.6,-20.3],[18.4,-21.4],[23.3,-20.4],[26.7,-18.6],[30.5,-14.9],[33.2,-13.5],[29.6,-7.1],[24.3,2.1],
        [20.1,8],[9.2,-4.5],[9.8,-9.8],[11,-7.2],[10.6,-8.8],[10.6,-8.8],[10.4,-9],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
    ]
    /// The eye's glint: its lids are drawn from here. (0, 0) where a frame has none.
    static let eye: [SIMD2<Float>] = [
        [6,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[-26,2],[-16,1],[-5,1],[5,2],[15,7],[23,15],[27,26],
        [30,41],[0,0],[0,0],[0,0],[0,0],[-49,24],[-42,15],[-33,9],[-25,4],[-17,2],[-9,1],[-3,1],
        [2,1],[5,1],[7,1],[-15,1],[-3,1],[9,0],[19,1],[29,4],[37,7],[7,1],[6,-2],[6,-5],
        [7,-8],[7,-9],[0,0],[8,8],[8,7],[7,6],[7,2],[7,-4],[7,-8],[0,0],[8,8],[7,4],
        [6,2],[2,2],[-3,2],[-7,2],[6,-4],[1,-4],[-4,-4],[-8,-4],[-12,-3],[-13,-1],[-13,0],[0,0],
        [0,0],[12,1],[12,3],[10,3],[6,1],[6,2],[6,3],[6,3],[6,3],[6,2],[6,1],[7,0],
        [7,1],[-13,7],[-7,-3],[-1,-13],[5,-19],[12,-22],[16,-21],[19,-20],[23,-18],[26,-19],[0,0],[19,9],
        [15,14],[4,4],[4,-1],[4,1],[4,-1],[4,-1],[4,-1],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
    ]
    /// The end of the snout: the song leaves from here. (0, 0) where a frame has none.
    static let nose: [SIMD2<Float>] = [
        [29,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[116.4,-11.4],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[96.3,-9.5],[78.4,-7.7],[63.8,-6.3],
        [52.6,-5.2],[43.7,-4.3],[36.3,-3.6],[30.5,-3],[26,-2.6],[-3.8,-1.1],[7.1,-0.2],[17.3,3.9],[25.3,11.9],[30.4,23],[33.6,34.7],[36.7,46.4],
        [39.9,61.3],[43.1,79.1],[44.3,84.7],[44,83.7],[44.9,84.3],[-34,8.4],[-23.5,2.5],[-12.9,-0.3],[-3,-1.1],[6,-0.9],[13.8,-0.8],[19.6,-0.8],
        [24.5,-0.9],[27.5,-1],[29.4,-1],[7.5,-2.5],[17.9,-7.2],[27,-12.5],[34.7,-14.5],[42.8,-12.5],[51,-9.5],[29.4,-1],[29.3,-1.1],[29.3,-1.5],
        [29.3,-2.2],[29.4,-2.5],[29.5,-2.3],[29.6,-2],[29.7,-1.6],[29.8,-0.9],[29.7,0.5],[29.4,1],[29.3,0.7],[29.2,0.1],[29.2,-0.5],[29.3,-0.9],
        [28.8,-1.5],[23.3,-3.1],[14.2,-4.3],[3,-4.8],[-8.7,-4.6],[-19,-3.8],[-26.5,-2.4],[-29.9,-0.6],[-28.8,1],[-23.3,-0.2],[-14.3,-2.3],[-3.1,-2.4],
        [8.5,-2.4],[18.9,-1.5],[26.5,0.8],[29.9,0.3],[29.3,-1.3],[29.4,2.4],[28.8,6.3],[28.4,8.1],[28.9,5.7],[29.3,2.7],[29.4,-0.1],[29.2,-3.3],
        [29.3,-1.8],[-1.4,-9.3],[5.4,-18.7],[13.6,-27.1],[21.4,-31.1],[29.1,-31.9],[34.4,-30.3],[38.5,-27.7],[43.1,-22.5],[46.8,-19],[44,-10.2],[38.9,0.5],
        [34.8,6.6],[25.6,-4.7],[26.3,-8.7],[27.1,-3.6],[26.9,-6.2],[26.9,-6.2],[26.8,-6.7],[0,0],[0,0],[0,0],[0,0],[0,0],
        [0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],[0,0],
    ]
    // END TIPS

    /// A frame, how many sixtieths of a second it is held, and where its anchor stands on the stage.
    typealias Cue = (frame: Int, ticks: Float, x: Float, y: Float)

    /// One of the whale's acts.
    struct Act {
        let cues: [Cue]
        /// Where in a stroke it starts from and where it leaves off.
        let from: Float, to: Float
        /// The tick its call goes out, and whether it is the low one. Negative for none.
        let call: Float
        let low: Bool
    }
    private static func run(_ first: Int, _ ticks: [Float], x: Float, y: Float) -> [Cue] {
        ticks.enumerated().map { (first + $0.offset, $0.element, x, y) }
    }

    /// The eye, close: shut in the dark, open on us, a glance ahead; then we fall back and it glides on.
    static let look: [Cue] = [
        (Pose.lid, 13, 92, 50), (Pose.lid + 1, 3, 92, 50), (Pose.lid + 2, 3, 92, 50), (Pose.lid + 3, 4, 92, 50), (Pose.lid + 4, 26, 92, 50),
        (Pose.lid + 6, 4, 92, 50), (Pose.lid + 5, 9, 92, 50),
        (Pose.back, 6, 93, 50), (Pose.back + 1, 5, 94, 49), (Pose.back + 2, 5, 95, 49), (Pose.back + 3, 5, 96, 49), (Pose.back + 4, 5, 97, 49),
        (Pose.back + 5, 5, 98, 48), (Pose.back + 6, 6, 98, 48), (Pose.back + 7, 6, 98, 48),
    ]
    /// Right over, slowly at the top of it, the pale grooved belly to us and one great fin standing.
    static let roll = Act(cues: run(Pose.roll, [5, 5, 5, 5, 6, 9, 15, 12, 7, 5, 5, 5, 5, 5, 5], x: 92, y: 53), from: 0.88, to: 0.38, call: -1, low: false)
    /// It gathers its head down, and lifts it, and the low call goes.
    static let hum = Act(cues: run(Pose.call, [6, 7, 9, 13, 5, 5, 5, 17, 10], x: 92, y: 48), from: 0.96, to: 0.88, call: 35, low: true)
    /// Down, the back arching over, and the flukes stand up out of it.
    static let dive = Act(cues: [
        (Pose.dive, 5, 125, 47), (Pose.dive + 1, 5, 115, 46), (Pose.dive + 2, 5, 106, 45), (Pose.dive + 3, 5, 99, 44), (Pose.dive + 4, 5, 93, 44), (Pose.dive + 5, 5, 88, 44),
        (Pose.dive + 6, 5, 84, 44), (Pose.dive + 7, 5, 81, 44), (Pose.dive + 8, 5, 78, 44), (Pose.dive + 9, 5, 76, 44), (Pose.dive + 10, 6, 74, 44), (Pose.dive + 11, 20, 72, 44),
    ], from: 0.75, to: 0.42, call: -1, low: false)
    /// And up out of the dark again.
    static let climb = run(Pose.climb, [5, 5, 5, 5, 5, 5, 6, 6, 6, 6], x: 92, y: 48)
    /// Once round its net of bubbles: away to the right, at us head on, past in front, and round behind.
    static let circle = Act(cues: run(Pose.circle, [7, 7, 7, 8, 18, 8, 8, 8, 8, 8, 5, 5, 5, 6, 7, 7], x: 92, y: 48), from: 0.75, to: 0.88, call: -1, low: false)
    /// Where on its way round it is, from how far through the frames.
    private static func round(_ turn: Float) -> SIMD2<Float> {
        let a = turn * 2 * .pi, near = sinf(a / 2)
        return SIMD2((92 - 20 * near * near + 27 * sinf(a)).rounded(), (48 + 2.4 * near * near).rounded())
    }
    /// What the steps bring, in this order.
    static let order: [Kind] = [.roll, .hum, .dive, .circle, .hum, .roll, .circle, .dive]

    /// The answer, from the tick it breaks the surface.
    static let comes: Float = 32
    /// Up and out through the island's black: the head, the body, and last the flukes.
    static let rise: [Cue] = [
        (Pose.up, 4, 113, 47), (Pose.up + 1, 4, 102, 45), (Pose.up + 2, 3, 91, 41), (Pose.up + 3, 3, 81, 35), (Pose.up + 4, 3, 72, 26), (Pose.up + 5, 3, 65, 14),
        (Pose.up + 5, 2, 68, 4), (Pose.up + 5, 2, 72, -8),
    ]
    static let line: Float = 65
    static let leap: [Cue] = [
        (Pose.breach, 3, 74, line), (Pose.breach + 1, 3, 74, line), (Pose.breach + 2, 3, 74, line), (Pose.breach + 3, 4, 74, line), (Pose.breach + 4, 5, 74, line),
        (Pose.breach + 5, 12, 74, line), (Pose.breach + 6, 10, 74, line), (Pose.breach + 7, 4, 74, line), (Pose.breach + 8, 4, 74, line), (Pose.breach + 9, 4, 74, line),
        (Pose.breach + 10, 3, 74, line), (Pose.breach + 11, 3, 74, line), (-1, 5, 74, line),
        (Pose.settle, 5, 78, line - 5), (Pose.settle + 1, 6, 78, line - 5), (Pose.settle + 2, 6, 78, line - 5), (Pose.rest + 1, 4, 78, line - 5), (Pose.rest + 2, 7, 78, line - 5),
        (Pose.rest + 1, 3, 78, line - 5), (Pose.rest, 1, 78, line - 5),
    ]
    static let liftTicks: [Float] = [7, 7, 7, 8, 40, 10, 4, 3, 8]

    /// How far each column of the body goes with the stroke, and how far behind the flukes' it runs.
    private static let sway: [SIMD2<Float>] = (0..<spine).map { i in
        let s = (29 - Float(i + tail)) / 86
        let e = powf(max(0, (s - 0.3) / 0.7), 1.55) + 0.1 * max(0, (0.3 - s) / 0.3)
        return SIMD2(e, 2.5 * (s - 1))
    }

    enum Kind { case roll, hum, dive, circle }
    /// What it is doing. `ready` hurries the stroke to where the act starts.
    private enum Doing: Equatable { case look, swim, ready(Kind), act(Kind), sinking, climbing, rise, leap }

    private let store: UnsafeMutablePointer<Float>
    private let count: Int
    private let deep: PixelWhaleDeep
    private let off: SIMD2<Float>

    private var doing = Doing.look
    /// Ticks into it, the cue it is on, and ticks into the cue.
    private var tick: Float = 0, cue = 0, held: Float = 0
    private var clock: Float = 0
    private var eager: Float = 0
    private var steps = 0, big = 0
    private var waiting: Kind?
    private var lastBig: Float = 0, own = 0

    // The stroke.
    private var phase: Float = 0.04, finPhase: Float = 10.5 / 12
    private var hard = false
    private var pull: Float = -1
    private var bob: Float = 1, lean: Float = 0
    private var pos = SIMD2<Float>(92, 48)
    private var fromPhase: Float = 0, byPhase: Float = 0, fromFin: Float = 0, byFin: Float = 0, readyFor: Float = 8
    private var fromPos = SIMD2<Float>(92, 48)

    // What is drawn.
    private var frame = -1, at = SIMD2<Float>(92, 48), swims = false
    private var lid = -1, lidAt = SIMD2<Float>(0, 0)
    private var light: Float = 1, reach: Float = 0, glow: Float = 0
    private var slid: Float = 0, slide: Float = 24, sink: Float = 0
    private var shimmer: Float = 0
    private var blinkAt: Float = 4.2
    private var nextCall: Float = 1.45

    // The answer.
    private var answered = false, after: Float = 0, broke = false, fell = false, blown: Float = 0

    // The message bar (TalkSimulation): your voice is its song, standing in the water behind it.
    var talk: TalkCues?
    /// Across the bar. It's the longest of them, so it holds further along than the others do.
    private static let talkingAt: Float = 0.78
    /// Art pixels a second, always the same, so a word is as long whenever you say it.
    private static let talkingSpeed: Float = 72
    /// From its middle back to where the flukes leave the water behind.
    private static let astern: Float = 70
    /// Since it was told to leave.
    private var going: Float = 0
    /// Where it holds in the message bar.
    private let home: Float

    convenience init(size: SIMD2<Float>) { self.init(size: size, columns: Self.columns) }

    /// In the message bar, swimming in.
    convenience init(talkingIn size: SIMD2<Float>) {
        self.init(size: size, columns: min(max(Int((size.x / Self.art).rounded(.up)), 8), 640))
        talk = TalkCues()
        deep.voice = TalkTrail()
        doing = .swim; swims = true; frame = 0; lid = -1; reach = 0; bob = 0
        finPhase = 6.5 / 12; pos = SIMD2(-Self.astern, 48); at = pos
    }

    private init(size: SIMD2<Float>, columns: Int) {
        deep = PixelWhaleDeep(cols: columns)
        count = Self.gridAt + deep.cells
        home = (Float(columns) * Self.talkingAt).rounded()
        store = .allocate(capacity: count)
        store.initialize(repeating: 0, count: count)
        reach = 7
        off = SIMD2(((size.x / Self.art - Float(columns)) / 2).rounded(), (size.y / Self.art).rounded(.up) - Float(Self.rows))
        show(Self.look[0]); lid = frame; lidAt = at; frame = Pose.near
        write()
    }
    deinit { store.deallocate() }

    private static func ease(_ t: Float) -> Float { let u = min(max(t, 0), 1); return u * u * (3 - 2 * u) }

    // MARK: A step

    func step(dt: Float, life: IslandLife) {
        clock += dt
        // Half way up after ten seconds, most of the way after thirty, and never frantic.
        eager = talk == nil ? 1 - expf(-clock / 15) : 0.5
        glow = max(glow - dt * 1.7, 0)

        if life.landed >= 0 && !answered { answer() }
        if !answered && Int(life.steps) > steps {
            steps = Int(life.steps)
            waiting = Self.order[big % Self.order.count]
            big += 1
            glow = 1
        }
        if answered { after += dt * 60 }

        let ticks = dt * 60
        slide = talk == nil ? 24 * (1 + 0.55 * eager) : Self.talkingSpeed
        sink = 0
        switch doing {
        case .look: looking(ticks)
        case .swim: swimming(dt)
        case .ready(let k): readying(ticks, k)
        case .act(let k): acting(ticks * (1 + 0.22 * min(eager, 1)), k)
        case .sinking: sinking(ticks)
        case .climbing: climbing(ticks * (1 + 0.22 * min(eager, 1)))
        case .rise: rising(ticks)
        case .leap: leaping(dt)
        }
        if answered && after < Self.comes { goDark() }
        slid += slide * dt
        if !answered || after < 157 || after > 200 { shimmer += dt }
        stir(dt)
    }

    /// The answer came. If it is swimming it throws itself up; from anywhere else what it is doing goes
    /// on while the light leaves it. Either way it comes through the surface on the same tick.
    private func answer() {
        answered = true
        after = 0; waiting = nil
        deep.answer()
        switch doing {
        case .swim, .ready: hurry(to: 0.33, in: 8); doing = .rise; tick = 0; cue = -1; pull = -1
        default: break
        }
    }
    private func goDark() {
        sink = 95 * Self.ease(after / 14)
        slide *= 0.5
        if after > 20 { deep.near(surface: Self.line, at: 80) }
        if doing != .rise { light = max(1 - floor(after / 5) * 0.25, 0) }
        // It leaves the light behind it as it goes up toward ours.
        if after + 0.5 >= Self.comes {
            doing = .leap; cue = 0; held = 0; swims = false; light = 1; reach = 0; lid = -1
            show(Self.leap[0])
        }
    }

    private func show(_ c: Cue) { frame = c.frame; at = SIMD2(c.x, c.y); swims = false }
    /// Runs a list of cues; true once past its end.
    private func play(_ cues: [Cue], _ ticks: Float) -> Bool {
        held += ticks
        while cue < cues.count && held >= cues[cue].ticks { held -= cues[cue].ticks; cue += 1 }
        if cue >= cues.count { return true }
        show(cues[cue])
        return false
    }

    // MARK: The first look

    private func looking(_ ticks: Float) {
        tick += ticks
        let done = play(Self.look, ticks)
        slide = 0
        if done {
            // It is a pixel or two larger in the last of these than when it swims, so it eases on.
            doing = .swim; tick = 0; reach = 0; lid = -1
            phase = 0.04; finPhase = 6.5 / 12; pos = SIMD2(92, 48); bob = 0
            return
        }
        if frame >= Pose.lid && frame < Pose.back {
            lid = frame; lidAt = at; frame = Pose.near
            // The light finds the eye first, in rings that widen a step at a time.
            reach = (7 + 27 * Self.ease(tick / 26)).rounded()
        } else {
            lid = -1
            reach = 34 + 34 * Self.ease((tick - 62) / 22) + 130 * Self.ease((tick - 78) / 22)
            slide = 40 * Self.ease((tick - 60) / 30)
        }
    }

    // MARK: Swimming

    private func swimming(_ dt: Float) {
        swims = true; frame = 0; lid = -1; tick += dt * 60
        let quick = min(eager, 1.2)
        // A pull of both fins drives it on: the tail beats harder with it.
        if pull >= 0 {
            pull += dt * 60 * (1 + 0.2 * quick)
            if pull >= 51 { pull = -1; finPhase = 5.0 / 12 }
        }
        let driven = pull >= 0 ? sin(min(pull / 51, 1) * .pi) : 0
        let old = phase
        phase += dt * (0.44 + 0.30 * quick + 0.35 * driven)
        if floor(phase * 2) != floor(old * 2) { hard = quick > 0.62 }
        finPhase += dt * (0.22 + 0.10 * quick)
        bob += (1 - bob) * min(dt * 1.2, 1)
        let rock = clock * (0.75 + 0.2 * quick)
        let want = SIMD2(92 + 4 * sin(clock * 0.42) * bob + 7 * driven, 48 + 1.8 * sin(rock) * bob)
        if let talk { crossBar(dt, to: want + SIMD2(home - 92, 0), leaving: talk.leaving) } else { pos += (want - pos) * min(dt * 3.2, 1) }
        lean += (-2.4 * cos(rock) * bob - lean) * min(dt * 3, 1)
        if talk == nil { slide *= 1 + 0.6 * driven }
        at = SIMD2(abs(pos.x - at.x) > 0.62 || talk == nil ? pos.x.rounded() : at.x, pos.y.rounded())

        // Its blink, slow and not often.
        if clock > blinkAt { blinkAt = clock + 0.20; lidBlink = clock }
        let b = clock - lidBlink
        if b < 0.22 { lid = b < 0.05 || b > 0.17 ? Pose.eyeHalf : Pose.eyeShut } else if blinkAt < clock + 0.1 { blinkAt = clock + 4.6 }

        if talk == nil && clock > nextCall {
            deep.call()
            nextCall = clock + 2.5 - 0.9 * min(eager, 1)
        }
        if let k = waiting { waiting = nil; begin(k); return }
        // With no step for a while it finds something to do by itself.
        if tick > 60 && clock - lastBig > 5.6 - 1.6 * min(eager, 1) && pull < 0 {
            lastBig = clock; own += 1
            if own % 3 == 0 && talk == nil { begin([Kind.dive, .roll, .circle][own / 3 % 3]) } else { pull = 0 }
        }
    }
    private var lidBlink: Float = -9

    /// In the message bar: in from the left as the bar opens, a place to hold, and off to the right
    /// when the talking is over.
    private func crossBar(_ dt: Float, to: SIMD2<Float>, leaving: Bool) {
        pos.y += (to.y - pos.y) * min(dt * 3.2, 1)
        if leaving {
            going += dt
            pos.x += (90 + 1500 * going) * dt
        } else {
            let u = min(clock / 0.95, 1)
            pos.x = u < 1 ? -36 + (home + 36) * (1 - pow(1 - u, 3)) : pos.x + (to.x - pos.x) * min(dt * 3.2, 1)
        }
    }

    /// Eases the stroke, the fins and its place to where a drawn act begins.
    private func hurry(to p: Float, in n: Float? = nil) {
        fromPhase = phase; fromFin = finPhase; fromPos = pos
        byPhase = p - (phase - floor(phase))
        // On round the way it was going, unless it has only just gone past.
        if byPhase < -0.35 { byPhase += 1 }; if byPhase > 0.65 { byPhase -= 1 }
        byFin = 10.5 / 12 - (finPhase - floor(finPhase))
        if byFin < -0.5 { byFin += 1 }; if byFin > 0.5 { byFin -= 1 }
        readyFor = n ?? (8 + 16 * abs(byPhase))
        tick = 0; lid = -1; pull = -1
    }
    private func begin(_ k: Kind) {
        lastBig = clock
        doing = .ready(k)
        hurry(to: act(k).from)
        if k == .hum { deep.hush() }
    }
    private func act(_ k: Kind) -> Act {
        switch k { case .roll: return Self.roll; case .hum: return Self.hum; case .dive: return Self.dive; case .circle: return Self.circle }
    }
    /// The swim, on its way to a place in the stroke; `y` is the row the act stands on.
    private func ready(_ ticks: Float, y: Float) -> Bool {
        tick += ticks
        let u = Self.ease(tick / readyFor)
        phase = fromPhase + byPhase * u; finPhase = fromFin + byFin * u
        pos = fromPos + (SIMD2(92, y) - fromPos) * u
        bob = 1 - u; lean *= 1 - min(ticks * 0.12, 1)
        swims = true; frame = 0; at = SIMD2(pos.x.rounded(), pos.y.rounded())
        return tick >= readyFor
    }
    private func readying(_ ticks: Float, _ k: Kind) {
        if k == .circle { slide *= 1 - 0.85 * Self.ease(tick / readyFor) }
        if ready(ticks, y: k == .roll ? 53 : 48) { doing = .act(k); tick = 0; cue = 0; held = 0; show(act(k).cues[0]) }
    }

    // MARK: Its acts

    private func acting(_ ticks: Float, _ k: Kind) {
        let a = act(k), before = tick
        tick += ticks
        if a.call >= 0 && before < a.call && tick >= a.call {
            stirred(); deep.call(low: a.low); glow = max(glow, 0.8)
            nextCall = clock + 2.4
        }
        if k == .circle {
            slide *= 0.12 + 0.88 * Self.ease((tick - 96) / 22)
            if before < 8 && tick >= 8 { deep.wreath(at: [77, 50]) }
        }
        if k == .hum && tick < a.call { deep.chorus() }
        if k == .hum { slide *= 1 - 0.6 * Self.ease(tick / 20) * (1 - Self.ease((tick - 40) / 20)) }
        if k == .dive {
            sink = -46 * Self.ease((tick - 12) / 22) * (1 - 0.6 * Self.ease((tick - 50) / 16))
            slide *= 1 - 0.7 * Self.ease((tick - 20) / 30)
        }
        guard play(a.cues, ticks) else {
            if k == .circle { at = Self.round((Float(cue) + held / a.cues[cue].ticks) / 16) }
            return
        }
        if k == .dive { doing = .sinking; tick = 0; return }
        swimOn(from: a.to)
    }
    private func swimOn(from p: Float) {
        phase = p; finPhase = 10.5 / 12; bob = 0; lean = 0
        pos = at; swims = true; frame = 0; doing = .swim; tick = 0; lastBig = clock
        nextCall = max(nextCall, clock + 0.25)
    }
    /// The flukes slip under, slowly and then faster, and there is only the dark for a breath.
    private func sinking(_ ticks: Float) {
        tick += ticks
        let d = (0.045 * tick * tick).rounded(.down)
        if tick > 6 && Int(tick / 6) != Int((tick - ticks) / 6) { deep.bubbles(at: [100, min(44 + d, 64)], count: 1) }
        frame = d < 26 ? Pose.dive + 11 : -1
        at = SIMD2(72, 44 + d)
        sink = -34; slide *= 0.4
        if tick > 30 { doing = .climbing; tick = 0; cue = 0; held = 0; show(Self.climb[0]) }
    }
    private func climbing(_ ticks: Float) {
        tick += ticks
        sink = 40 * (1 - Self.ease((tick - 20) / 34))
        slide *= 0.4 + 0.6 * Self.ease(tick / 50)
        if play(Self.climb, ticks) { swimOn(from: Self.dive.to) }
    }

    // MARK: The answer

    private func rising(_ ticks: Float) {
        light = 1
        if cue < 0 {
            if ready(ticks, y: 48) { cue = 0; held = 0; show(Self.rise[0]) }
            return
        }
        if play(Self.rise, ticks) { frame = -1 }
    }

    private func leaping(_ dt: Float) {
        // The water stops for the last of the story, and moves again once it has been seen.
        slide = after > 200 ? 5 : 0; sink = 0
        let ticks = dt * 60
        if !broke { broke = true; deep.breach(surface: Self.line, at: 79) }
        let resting = cue >= Self.leap.count
        if !resting { _ = play(Self.leap, ticks) }
        if frame >= Pose.breach && frame <= Pose.breach + 5 { streams(dt) }
        if frame == Pose.breach + 11 && !fell { fell = true; deep.splash(at: 80, wide: 0) }
        if frame >= Pose.settle || resting { rest(dt) }
    }

    /// The water it carried up, running off the edge of the fin.
    private func streams(_ dt: Float) {
        // The strands hang from where the fin stops, so they fall straight and side by side.
        if frame >= Pose.breach + 5 {
            let held = Pose.breach + 5
            let root = at + Self.eye[held] + SIMD2(-5, 4), tip = at + Self.near[held]
            for i in 0..<5 {
                let f: Float = [0.96, 0.80, 0.62, 0.47, 0.30][i]
                // Each begins in its own time, so they never hang level.
                if after < Self.comes + 18 + [5, 0, 9, 3, 7][i] { continue }
                deep.pour(i, from: root + (tip - root) * f + SIMD2(0, 3), dt: dt)
            }
        }
    }

    /// At the surface: the breath, the look, and then quiet life for as long as the frame is held.
    private func rest(_ dt: Float) {
        let t = after
        let s = max(t - 200, 0)
        if t >= 122 && blown == 0 { blown = t; deep.blow(at: at + Self.blow[Pose.rest]) }
        if t - blown > 9.4 * 60 && blown > 0 { blown = t; deep.blow(at: at + Self.blow[Pose.rest]) }
        if cue >= Self.leap.count {
            frame = Pose.rest
            // Breath going in and out, and the swell under it.
            if s > 0 { frame = Pose.rest + [0, 1, 2, 1][Int(s / 28) % 4] }
        }
        lid = -1
        guard frame >= Pose.settle else { return }
        // It comes up looking ahead, finds us, shuts its eye and opens it.
        lidAt = at + Self.eye[frame]
        let b: Float = t < 200 ? t - 150 : (s + 60).truncatingRemainder(dividingBy: 230) - 214
        lid = b >= 0 && b < 10 ? (b < 2 || b >= 8 ? Pose.lookHalf : Pose.lookShut) : t < 136 ? Pose.lookAhead : Pose.lookOpen
        if t > 200 { let g = s.truncatingRemainder(dividingBy: 640); if g > 330 && g < 440 && !(b >= 0 && b < 10) { lid = Pose.lookAhead } }
    }
    /// At rest its fins lie under the water, out of sight; now and then one is lifted out and laid back.
    private var restFin: Int {
        guard frame >= Pose.rest && frame < Pose.lift && after > 200 else { return -1 }
        var u = (after - 200).truncatingRemainder(dividingBy: 760) - 420
        if u >= 0 { for (i, n) in Self.liftTicks.enumerated() { if u < n { return Pose.lift + i }; u -= n } }
        return -1
    }

    // MARK: What the water feels

    /// Whole pixels up for a column of the body.
    private func liftAt(_ i: Int) -> Float {
        let c = Self.sway[i], amp: Float = hard ? 8.5 : 7
        return floorf(amp * c.x * sinf(phase * 2 * .pi - c.y) + lean * (Float(i + Self.tail) - 4) / 40 + 0.5)
    }
    private var tailFrame: Int { let p = phase - floorf(phase); return (hard ? Pose.hard : Pose.tail) + Int(p * 24 + 0.5) % 24 }
    private var fins: (Int, Int) {
        if pull >= 0 {
            var u = pull; let n: [Float] = Self.pullTicks
            for i in 0..<10 { if u < n[i] { return (Pose.row + i, Pose.rowfar + i) }; u -= n[i] }
            return (Pose.row + 9, Pose.rowfar + 9)
        }
        let q = Int((finPhase - floorf(finPhase)) * 12) % 12
        return (Pose.fin + q, Pose.far + q)
    }
    private static let pullTicks: [Float] = [4, 4, 5, 4, 4, 4, 5, 9, 6, 6]

    private var body = PixelWhaleDeep.Whale()
    /// The end of the near fin, or as far along it as the stage still shows; there the water it turns
    /// over rolls up and down.
    private func seen(_ tip: SIMD2<Float>) -> SIMD2<Float> {
        let foot: Float = 59 - at.y, root = SIMD2<Float>(-2, 9), roll = SIMD2<Float>(0, 4.4 * sinf(slid / 8))
        if tip.y <= foot || tip.y <= root.y + 1 { return at + tip + roll }
        return at + root + (tip - root) * max((foot - root.y) / (tip.y - root.y), 0.2) + roll
    }
    private func stirred() {
        var w = PixelWhaleDeep.Whale()
        w.farStirs = 0
        if swims {
            let t = tailFrame, up = liftAt(0), hold = liftAt(2 - Self.tail)
            w.fluke = at + SIMD2(Float(Self.tail), -up) + (Self.fluke1[t] + Self.fluke2[t]) / 2
            w.fin = seen(Self.near[fins.0] - SIMD2(0, hold))
            w.voice = at + SIMD2(30, -1 - liftAt(Self.spine - 1))
            w.facing = -lean / 40
        } else if frame >= Pose.back + 6 && doing != .sinking {
            let a = Self.fluke1[frame], b = Self.fluke2[frame], n = Self.near[frame], v = Self.nose[frame]
            // Round its net it leaves nothing on the side it is about to swim into.
            let turned = frame > Pose.circle + 2 && frame < Pose.circle + 13
            if a != .zero && frame < Pose.breach && !turned { w.fluke = at + (a + b) / 2 } else { w.flukeStirs = 0 }
            if n != .zero && frame < Pose.circle { w.fin = seen(n) } else { w.finStirs = 0 }
            w.voice = at + v
            if frame >= Pose.dive && frame < Pose.climb { w.facing = 0.7 }
        } else { w.flukeStirs = 0; w.finStirs = 0; w.voice = at }
        body = w
    }
    private func stir(_ dt: Float) {
        stirred()
        deep.step(dt: dt, whale: body, slide: slide, sink: sink, eager: min(eager, 1))
        if let talk { deep.hear(talk.voice, row: 50 + (pos.y - 48) * 0.6, at: at.x - Self.astern) }
    }

    // MARK: The field

    private func write() {
        let f = store
        f[0] = 1; f[1] = Float(frame); f[2] = at.x; f[3] = at.y
        f[4] = Float(lid); f[5] = lidAt.x; f[6] = lidAt.y
        f[7] = answered && after >= Self.comes ? Self.line : 0
        f[8] = Float(restFin)
        let (a, b) = fins
        f[9] = Float(a); f[10] = Float(b); f[11] = Float(tailFrame); f[12] = swims ? 1 : 0
        f[13] = light; f[14] = reach.rounded()
        f[15] = answered && after >= Self.comes ? 0 : 1
        f[16] = off.x; f[17] = off.y; f[18] = slid.rounded(); f[19] = shimmer; f[20] = glow; f[21] = Self.art
        f[22] = doing == .rise && cue >= 0 ? 1 : 0
        for i in 0..<Self.spine { f[Self.liftsAt + i] = swims ? liftAt(i) : 0 }
        if !swims { f[9] = 0; f[10] = 0; f[11] = 0 }
        deep.write(into: f, at: Self.deepAt, grid: Self.gridAt)
    }
    var field: [Float] { write(); return Array(UnsafeBufferPointer(start: store, count: count)) }

    /// With Reduce Motion, in the message bar: a long glide, its song behind it.
    static func still(talkingIn size: SIMD2<Float>, voice: Float) -> [Float] {
        let s = IslandPixelWhaleSim(talkingIn: size)
        s.at = SIMD2(s.home, 48); s.phase = 0.04; s.finPhase = 10.5 / 12
        s.deep.sing(.level(voice, row: 50, from: 10, to: Int(s.home - astern)), front: s.home - astern)
        return s.field
    }

    /// For Reduce Motion: the end of the story, held.
    static func settled(size: SIMD2<Float>) -> [Float] {
        let s = IslandPixelWhaleSim(size: size)
        s.answered = true; s.after = 180; s.doing = .leap; s.cue = leap.count; s.reach = 0
        s.frame = Pose.rest; s.at = SIMD2(78, line - 5); s.lid = Pose.lookOpen; s.lidAt = s.at + eye[Pose.rest]
        s.deep.rest(surface: line, middle: 80, blowhole: s.at + blow[Pose.rest])
        return s.field
    }
}

/// The whale's deep: everything in the scene that isn't the whale. The rings of its call and what
/// they light, the plankton its fins and flukes stir, the few things that drift past, the bubbles,
/// and at the end the water it throws, the light on the surface, and the breath it leaves hanging.
///
/// The whale's own simulation tells it each step where the whale is (`Whale`), and when something
/// happens: `call`, `wreath`, `answer`, `breach`, `splash`, `blow`. It keeps no clock but its own
/// and allocates nothing once made. Everything drawn stands on whole art pixels.
///
/// Whatever is a pixel or a line is painted into a grid the size of the stage when the field is
/// read, as sparks (wd_spark: a hue times 8 plus a step): 256 and up behind the whale, 512 and up
/// in front of it. The rings, the drawn pieces and the breath go over as places, and the shader
/// draws them.
///
/// Its part of the field, `size` floats, and then the grid, `cells` floats:
///   0      a slow tick, for the comb's lights
///   1      how much of the deep there is, 1 while it searches, 0 once it has risen out of it
///   2, 3   in the message bar: how wide the grid is, and the light everything stands in. 0 in the island
///   4      the light from above on the whale's back, 0 to 1, as it rises
///   5, 6   the breath's foot, art pixels
///   7, 8   how far round the breath has come, and how much of it is left
///   9-11   unused
///   12-43  eight rings: center, radius, and strength (1 to 3) plus which way it faced times 4
///   44-79  nine pieces: the piece plus 1 plus its frame times 32 (0 for none), its top left, and its
///          layer (0 far, 1 middle, 2 near) plus 4 when turned over. 0 and 1 are far, 7 and 8 are
///          spare: near ones, drawn in front of the whale, which the picture is better without
final class PixelWhaleDeep {
    static let size = 80
    static let rows = 42, top = 27
    /// How wide it is, art pixels: the island's stage, or the whole of the message bar.
    private let cols: Int
    let cells: Int
    private static let ringAt = 12, driftAt = 44
    private static let rings = 8, slots = 9

    /// Where the whale is, art pixels, as of this step.
    struct Whale {
        /// Where its voice leaves it, and the way it faces, radians (0 right, down positive).
        var voice = SIMD2<Float>(120, 50)
        var facing: Float = 0
        /// The tips that stir the water: the flukes', the near fin's, the far fin's.
        var fluke = SIMD2<Float>(20, 50)
        var fin = SIMD2<Float>(90, 64)
        var farFin = SIMD2<Float>(84, 40)
        /// 0 for a tip that is out of sight, or that the whale hides.
        var flukeStirs: Float = 1, finStirs: Float = 1, farStirs: Float = 1
    }

    /// The pieces by number (wd_pieces): how many frames, how wide, how tall.
    static let shape: [SIMD3<Int32>] = [
        [6, 21, 27],  // 0 bigJelly
        [4, 9, 14],  // 1 smallJelly
        [1, 9, 13],  // 2 comb
        [6, 50, 13],  // 3 chain
        [6, 42, 25],  // 4 ray
        [4, 25, 41],  // 5 kelp
        [4, 36, 15],  // 6 frond
        [4, 29, 11],  // 7 squid
        [6, 31, 19],  // 8 turtle
        [4, 20, 12],  // 9 nautilus
        [4, 21, 27],  // 10 mola
        [4, 21, 16],  // 11 angler
        [6, 58, 14],  // 12 oarfish
        [4, 21, 30],  // 13 pen
    ]
    /// Pieces by number.
    enum Piece {
        static let bigJelly = 0, smallJelly = 1, comb = 2, chain = 3, ray = 4, kelp = 5, frond = 6
        static let squid = 7, turtle = 8, nautilus = 9, mola = 10, angler = 11, oarfish = 12
        static let pen = 13
    }
    /// What turns up in the middle distance, in this order, so no two alike meet; and far off.
    private static let order: [Int] = [4, 1, 5, 8, 2, 12, 0, 7, 13, 10, 1, 6, 11, 4, 5, 9, 0, 3, 8, 13, 2, 7]
    private static let farOrder: [Int] = [6, 1, 9, 3, 7, 1, 11]
    /// How each kind moves of its own accord: across, up or down (art pixels a second), frames a second.
    private static let gait: [SIMD3<Float>] = [
        [-1, -2.2, 6], [0, -2.8, 5], [1, -1.2, 0], [3, 0.6, 5], [9, -0.8, 6], [0, 0, 2.6], [-1, 0.7, 2.4], [13, 0.5, 6],
        [6, -0.7, 5], [3, 0.3, 4], [4, 0.2, 4], [2, 0.4, 3.5], [8, -0.4, 7], [0, 0, 2.2],
    ]

    // MARK: What it keeps

    private var clock: Float = 0
    /// How far the water has slid past, and down, since the start; everything in it is kept in
    /// the water's own places.
    private var slid: Float = 0, sunk: Float = 0
    private var seed: UInt32 = 77
    private var life: Float = 1
    private(set) var answered = false
    private var dawn: Float = 0
    private var whale = Whale()

    private struct Ring { var x: Float = 0, y: Float = 0, r: Float = 0, how = 0, dir = 0 }
    private var ring = [Ring](repeating: Ring(), count: rings)
    private var owed: (at: Float, how: Int) = (-1, 0)

    private struct Drift { var id = -1, x: Float = 0, y: Float = 0, phase: Float = 0, flip = false, wait: Float = 0 }
    private var drift = [Drift](repeating: Drift(), count: slots)
    private var next = 0, nextFar = 0

    /// Three threads of plankton: off the flukes, the near fin, the far fin. Points are kept where they
    /// were dropped; the eddies turn them when they are painted, so nothing drifts out of true.
    private static let threads = 3, points = 240, eddies = 10
    private struct Point { var x: Float = 0, y: Float = 0, born: Float = -99, eddy = 0, start = false }
    private struct Eddy { var x: Float = 0, y: Float = 0, born: Float = -99, spin: Float = 0, wide: Float = 1, grown: Float = 1, angle: Float = 0 }
    private let point: UnsafeMutablePointer<Point>
    private let eddy: UnsafeMutablePointer<Eddy>
    private var tx: Float = 0, ty: Float = 0
    private var headAt = [Int](repeating: 0, count: threads)
    private var eddyAt = [Int](repeating: 0, count: threads)
    private var going = [Bool](repeating: false, count: threads)
    private var lastTip = [SIMD2<Float>](repeating: .zero, count: threads)
    private var turnTip = [SIMD2<Float>](repeating: .zero, count: threads)
    private var way = [Float](repeating: 0, count: threads)
    private var soft = [SIMD2<Float>](repeating: .zero, count: threads)
    private var give: Float = 0.06
    private var shedAt = [Float](repeating: 0, count: threads)

    /// Plankton hanging in the water in thin bent wisps, dark until something wakes it.
    private static let each = 6
    private let patches: Int, grains: Int
    private struct Grain { var x: Float = 0, y: Float = 0, lit: Float = -99, big = false }
    private var third = 0
    /// How many of the rings below are out.
    private var out = 0
    /// The rings that are out, for the grains to look at: center, radius, radius less four.
    private var near4 = [SIMD4<Float>](repeating: .zero, count: rings)
    private var grain: [Grain]

    /// The shoal.
    private static let most = 20
    private struct Fish { var x: Float = 0, y: Float = 0, yaw: Float = 0, want: Float = 0, turnAt: Float = -1, near = false }
    private var fish = [Fish](repeating: Fish(), count: most)
    private var shoal = SIMD2<Float>(0, 0)
    private var many = 11
    private var facingLeft = false

    private struct Bubble { var x: Float = 0, y: Float = 0, born: Float = -99, life: Float = 1, size = 1, front = false }
    private static let bubbles = 40
    private var bubble = [Bubble](repeating: Bubble(), count: bubbles)
    private var bubbleAt = 0
    /// The wreath of bubbles: when it began, and the shoal at its middle.
    private var wreathAt: Float = -99

    /// The ending: water pouring off, the burst, the surface, the breath.
    private static let pours = 8, drops = 26
    private struct Drop { var x: Float = 0, y: Float = 0, vx: Float = 0, vy: Float = 0, born: Float = -99 }
    private var drop = [Drop](repeating: Drop(), count: pours * drops)
    private var dropAt = [Int](repeating: 0, count: pours)
    private var dropWait = [Float](repeating: 0, count: pours)
    private var surface: Float = 999, middle: Float = 76
    private var burstAt: Float = -99, burstX: Float = 0, burstWide: Float = 40, burstHigh: Float = 1
    private var blowAt: Float = -99, foot = SIMD2<Float>(0, 0)
    private var calmAt: Float = -99

    init(cols: Int) {
        self.cols = cols
        cells = cols * Self.rows
        patches = cols > 153 ? cols / 29 + 1 : 6
        grains = patches * Self.each
        grain = [Grain](repeating: Grain(), count: grains)
        point = .allocate(capacity: Self.threads * Self.points)
        point.initialize(repeating: Point(), count: Self.threads * Self.points)
        eddy = .allocate(capacity: Self.threads * Self.eddies)
        eddy.initialize(repeating: Eddy(), count: Self.threads * Self.eddies)
        begin()
    }
    deinit { point.deallocate(); eddy.deallocate() }

    private func chance() -> Float {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Float(seed >> 8) / 16_777_216
    }

    /// The dark at the start, with a few things already waiting in it for the first call.
    private func begin() {
        for i in 0..<patches { wisp(i, at: [Float(i) * 29 + 6, i % 2 == 0 ? 36 + chance() * 8 : 54 + chance() * 10]) }
        place(2, Piece.smallJelly, x: 131, y: 34)
        place(3, Piece.kelp, x: 60, y: 28)
        place(4, Piece.ray, x: 172, y: 39)
        place(0, Piece.smallJelly, x: 84, y: 54)
        drift[5].wait = 3.2; drift[6].wait = 9; drift[1].wait = 5
        next = 2; nextFar = 1
        gather(at: [28, 42], count: 11)
    }

    // MARK: The voice in the message bar

    /// Your voice along the water, nil in the island. With it the deep is always a little lit, as from
    /// far above, and nothing but the song stands out in it.
    var voice: TalkTrail? {
        didSet {
            guard oldValue == nil, voice != nil else { return }
            for s in 0..<Self.slots { drift[s] = Drift() }
            place(0, Piece.smallJelly, x: Float(cols) * 0.24, y: 40)
            place(1, Piece.frond, x: Float(cols) * 0.9, y: 50)
        }
    }
    /// How far an arc reaches over and under its middle at its loudest, and how far apart they stand.
    private static let voiceReach: Float = 14, voiceApart = 7
    private var voiceFront: Float = 1

    /// What's being said, as the flukes leave column `x` of the frame behind.
    func hear(_ said: Float, row: Float, at x: Float) {
        voiceFront = x
        voice?.lay(said, row: row, to: Int(x) + Int(slid.rounded()))
    }
    /// A voice that is there already, for a still picture.
    func sing(_ all: TalkTrail, front: Float) { voice = all; voiceFront = front }

    /// Your voice as its song: the front of a call every few pixels, standing in the water where it was
    /// sung, as tall as you were loud, one bright line with its swell behind it. In a silence each is a
    /// point. They go down the hour's colors, and the oldest come apart from their ends.
    private func paintVoice(_ g: UnsafeMutablePointer<Float>, _ voice: TalkTrail) {
        let slide = Int(slid.rounded()), front = max(voiceFront, 1), apart = Self.voiceApart
        for k in (slide / apart - 1)...((slide + cols) / apart + 1) {
            let column = k * apart, x = column - slide
            guard let a = voice.soft(column - 2), let b = voice.soft(column), let c = voice.soft(column + 2) else { continue }
            let away = front - Float(x), old = min(max(away / front, 0), 1)
            let far = Int(((a.said + b.said + c.said) / 3 * min(max(away / 10, 0), 1) * Self.voiceReach).rounded())
            let y = Int(b.row.rounded()), hue = old < 0.12 ? 0 : old < 0.36 ? 1 : old < 0.62 ? 2 : old < 0.84 ? 3 : 4
            let step = old < 0.36 ? 6 : old < 0.62 ? 5 : old < 0.84 ? 4 : 3
            if far < 2 {
                dot(g, x, y, min(hue + 1, 4), step - 2)
                if far > 0 { dot(g, x, y - 1, min(hue + 1, 4), step - 2) }
                continue
            }
            for v in -far...far {
                let u = Float(abs(v)) / Float(far), bow = Int(Float(v * v) / 44 + 0.5)
                // The old ones open into dashes, longest in the middle.
                if old > 0.5 && u > 0.25 && (v + far + k) % 4 == 0 { continue }
                if old > 0.76 && u > 0.4 && (v + far + k) % 4 == 1 { continue }
                dot(g, x + bow, y + v, hue, step - (u > 0.8 ? 1 : 0))
                if u < 0.72 { dot(g, x + bow + 1, y + v, min(hue + 1, 4), step - 2) }
                if u < 0.42 && far > 5 { dot(g, x + bow + 2, y + v, min(hue + 2, 4), step - 4) }
            }
        }
    }
    private func place(_ s: Int, _ id: Int, x: Float, y: Float) {
        drift[s] = Drift(id: id, x: x, y: y, phase: Float(s) * 1.7, flip: false, wait: 0)
    }
    private func wisp(_ i: Int, at p: SIMD2<Float>) {
        let bend = chance() * 6 - 3, tilt = chance() * 0.9 - 0.45
        for k in 0..<Self.each {
            let u = (Float(k) + chance() * 0.7) / Float(Self.each) * 2 - 1
            let x = p.x + u * 11, y = p.y + (1 - u * u) * bend + u * 11 * tilt + chance() * 2.4
            grain[i * Self.each + k] = Grain(x: x + slid, y: y + sunk, big: k % 2 == 1)
        }
    }
    private func gather(at p: SIMD2<Float>, count: Int) {
        shoal = p; many = min(count, Self.most); facingLeft = false
        for i in 0..<many {
            // A loose lens of fish, no two in a row.
            let a = Float(i) * 2.399963, r = (Float(i) / Float(many)).squareRoot()
            fish[i] = Fish(x: cos(a) * r * 17, y: sin(a) * r * 8, yaw: 0, want: 0, turnAt: -1, near: i % 3 != 2)
        }
    }

    // MARK: What the whale does

    /// It calls. The low call comes as two swells, lights further back, and everything it reaches
    /// answers with a small ring of its own.
    func call(low: Bool = false) {
        guard !answered else { return }
        send(low ? 3 : 2, from: whale.voice)
        if low { owed = (clock + 0.34, 2) }
    }
    private func send(_ strength: Int, from p: SIMD2<Float>) {
        var oldest = 0
        for i in 0..<Self.rings where ring[i].how == 0 || (ring[oldest].how != 0 && ring[i].r > ring[oldest].r) { oldest = i }
        let turn = Int((whale.facing / 0.392699).rounded())
        ring[oldest] = Ring(x: p.x + slid, y: p.y + sunk, r: 2, how: strength, dir: ((turn % 16) + 16) % 16)
    }

    /// It blows a spiral of bubbles round the shoal, which draws in to `middle` and turns as a ball.
    func wreath(at middle: SIMD2<Float>) {
        guard !answered else { return }
        wreathAt = clock
        gather(at: [middle.x + slid, middle.y + sunk], count: 9)
    }
    static let wreathSeconds: Float = 1.8

    /// The low call is coming: from here `chorus` may set the deep round the whale for it.
    func hush() { for j in 0..<3 { due[j] = true }; kept[0] = -1; kept[1] = -1 }
    /// While the whale gathers itself, a few things come to where it won't hide them, each only once
    /// its place is quite dark, so nothing is seen to arrive: weed behind the tail, a great jelly ahead
    /// and the shoal under the tail. The low call finds them there, and each one answers.
    func chorus() {
        for j in 0..<2 where due[j] {
            let id = j == 0 ? Piece.kelp : Piece.bigJelly
            let x: Float = j == 0 ? 17 : 139, y: Float = j == 0 ? 28 : 39, w = Float(Self.shape[id].y), h = Float(Self.shape[id].z)
            guard dark(x, y, w, h) else { continue }
            // Whatever drifts there unseen makes room; what is lit stays, and then this waits.
            var free = -1, blocked = false
            for s in 2..<7 where s != kept[0] && s != kept[1] {
                if drift[s].id < 0 { free = s; continue }
                let q = Self.shape[drift[s].id], dx = drift[s].x - slid, dy = drift[s].y - sunk
                let near = dx < x + w + 6 && dx + Float(q.y) > x - 6, unseen = dark(dx, dy, Float(q.y), Float(q.z))
                if unseen { if near { drift[s].id = -1 }; free = s } else if near { blocked = true }
            }
            if blocked || free < 0 { continue }
            drift[free] = Drift(id: id, x: x + slid, y: y + sunk, phase: 0, flip: false, wait: 0)
            kept[j] = free; due[j] = false
        }
        let p = shoal - SIMD2(slid, sunk)
        if due[2] && dark(48, 53, 34, 14) && dark(p.x - 18, p.y - 9, 36, 18) {
            gather(at: [65 + slid, 61 + sunk], count: 12); due[2] = false
        }
    }
    private var due = [false, false, false], kept = [-1, -1]
    /// Whether the voice lights nothing of a box on the stage.
    private func dark(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Bool {
        for i in 0...3 { for j in 0...2 {
            let px = x + w * Float(i) / 3, py = y + h * Float(j) / 2
            if px >= 0 && px < Float(cols) && heard(px, py) > 0 { return false }
        } }
        return true
    }

    /// Bubbles let go at a point.
    func bubbles(at p: SIMD2<Float>, count: Int, front: Bool = true) {
        for _ in 0..<count {
            bubble[bubbleAt] = Bubble(x: p.x + slid + chance() * 9 - 4.5, y: p.y + sunk + chance() * 6 - 3, born: clock + chance() * 0.25,
                                      life: 0.9 + chance() * 0.8, size: 1 + Int(chance() * 2.7), front: front)
            bubbleAt = (bubbleAt + 1) % Self.bubbles
        }
    }

    /// The answer has come: no more calls, and the deep goes dark behind it.
    func answer() { answered = true; owed = (-1, 0) }

    /// The surface is close, at this row: the first glints gather over where it will come through.
    func near(surface row: Float, at x: Float) { surface = row; middle = x }
    /// It has come up through the surface: water runs off `pour` from here on.
    func breach(surface row: Float, at x: Float) {
        near(surface: row, at: x)
        splash(at: x, wide: 24, high: 0.55)
    }
    /// Water running off one point of the whale (0 to 7): it falls straight from wherever the point was.
    func pour(_ i: Int, from p: SIMD2<Float>, dt: Float) {
        dropWait[i] -= dt
        guard dropWait[i] <= 0 else { return }
        dropWait[i] += 1.0 / 36
        drop[i * Self.drops + dropAt[i]] = Drop(x: p.x, y: p.y, vx: 0, vy: 6, born: clock)
        dropAt[i] = (dropAt[i] + 1) % Self.drops
    }
    /// It comes down: the slow heavy burst. `wide` is how much of the surface it breaks.
    func splash(at x: Float, wide: Float, high: Float = 1) {
        burstAt = clock; burstX = x; burstWide = wide; burstHigh = high; middle = x
        if high > 0.8 {
            calmAt = clock
            // What was still running off it goes into the burst.
            for i in 0..<drop.count { drop[i].born = -99 }
        }
    }
    /// It breathes out, and the breath stays: whole for seven seconds, then it thins over a second and
    /// a half. Call it again every nine or so for as long as the frame is held open.
    func blow(at p: SIMD2<Float>) { blowAt = clock; foot = p }

    // MARK: A step

    /// `slide` is how fast the water goes past to the left, `sink` how fast it goes past downward (the
    /// whale rising), art pixels a second. `eager` is how long it has been thinking, 0 to 1.
    func step(dt: Float, whale w: Whale, slide: Float, sink: Float, eager: Float) {
        clock += dt
        slid += slide * dt
        sunk -= sink * dt
        whale = w
        life += ((answered ? 0 : 1) - life) * min(dt * 7, 1)
        if answered && life < 0.04 { life = 0 }
        if owed.at > 0 && clock >= owed.at { send(owed.how, from: whale.voice); owed = (-1, 0) }

        // The rings widen fast from the head and then steadily.
        for i in 0..<Self.rings where ring[i].how != 0 {
            let grow = (ring[i].how == 1 ? 34 : 50 + 26 / (1 + ring[i].r * 0.06)) * dt * (answered ? 1.8 : 1)
            ring[i].r += grow
            if ring[i].how == 3 { answers(to: i, grow) }
            if ring[i].r > (ring[i].how == 1 ? 32 : 215) || (answered && life < 0.1) { ring[i].how = 0 }
        }
        give = min(dt * 6.5, 1)
        if w.flukeStirs > 0 { stir(0, w.fluke, 1) } else { going[0] = false }
        if w.finStirs > 0 { stir(1, w.fin, 0.85) } else { going[1] = false }
        if w.farStirs > 0 { stir(2, w.farFin, 0.7) } else { going[2] = false }
        moveGrains(dt)
        movePieces(dt, slide: slide, eager: eager)
        moveShoal(dt, eager: eager)
        if answered { dawn = min(dawn + dt * 1.5, 1) }
    }

    /// The low call's edge reaches the middle of a piece, or of the shoal, and it answers.
    private func answers(to k: Int, _ grow: Float) {
        for s in 2..<7 where drift[s].id >= 0 {
            let shape = Self.shape[drift[s].id]
            let p = SIMD2(drift[s].x - slid + Float(shape.y) / 2, drift[s].y - sunk + Float(shape.z) / 2)
            if reaches(k, p, grow) { send(1, from: p) }
        }
        let p = shoal - SIMD2(slid, sunk)
        if reaches(k, p, grow) { send(1, from: p) }
    }
    private func reaches(_ k: Int, _ p: SIMD2<Float>, _ grow: Float) -> Bool {
        if p.x < 6 || p.x > Float(cols - 6) { return false }
        let back = ring[k].r - simd_length(p - SIMD2(ring[k].x - slid, ring[k].y - sunk))
        return back >= 0 && back < grow
    }

    /// A tip moves through the water: a point where it was, and where it turns over at the end of a
    /// stroke, an eddy.
    private func stir(_ t: Int, _ tip: SIMD2<Float>, _ wide: Float) {
        if answered { going[t] = false; return }
        // The water gives a little behind the tip, so a thread bends and never has a corner. A tip that
        // has jumped starts a new one.
        let hx = tip.x - soft[t].x, hy = tip.y - soft[t].y
        if !going[t] || hx * hx + hy * hy > 260 { soft[t] = tip; going[t] = false }
        else { soft[t].x += hx * give; soft[t].y += hy * give }
        let p = SIMD2(soft[t].x + slid, soft[t].y + sunk)
        if !going[t] { lastTip[t] = p; turnTip[t] = p; way[t] = 0; shedAt[t] = p.x }
        let dx = p.x - lastTip[t].x, dy = p.y - lastTip[t].y
        guard !going[t] || dx * dx + dy * dy > 1.7 else { return }
        let dir: Float = dy > 0 ? 1 : -1
        if way[t] == 0 { way[t] = dir }
        // It has turned for good once it has come back a pixel and a half from the furthest it got.
        if (p.y - turnTip[t].y) * way[t] >= 0 { turnTip[t] = p }
        else if abs(p.y - turnTip[t].y) > 1.5 {
            eddyAt[t] += 1
            let e = turnTip[t]
            eddy[t * Self.eddies + eddyAt[t] % Self.eddies] = Eddy(x: e.x, y: e.y - way[t] * 4, born: clock, spin: way[t], wide: wide)
            way[t] = -way[t]; turnTip[t] = p; shedAt[t] = p.x
        } else if p.x - shedAt[t] > 27 * wide {
            // A long even pull leaves them too, one over and one under.
            eddyAt[t] += 1
            let s: Float = eddyAt[t] & 1 == 0 ? 1 : -1
            eddy[t * Self.eddies + eddyAt[t] % Self.eddies] = Eddy(x: p.x, y: p.y - s * 4, born: clock, spin: s, wide: wide)
            shedAt[t] = p.x
        }
        point[t * Self.points + headAt[t]] = Point(x: p.x, y: p.y, born: clock, eddy: eddyAt[t], start: !going[t])
        headAt[t] = (headAt[t] + 1) % Self.points
        lastTip[t] = p; going[t] = true
    }

    private func moveGrains(_ dt: Float) {
        for p in 0..<patches {
            let m = p * Self.each + Self.each / 2
            if grain[m].x - slid < -16 {
                wisp(p, at: [Float(cols) + 14 + chance() * 6, p % 2 == 0 ? 36 + chance() * 8 : 54 + chance() * 10])
            }
            let y = grain[m].y - sunk, up: Float = y > 78 ? -52 : y < 24 ? 52 : 0
            if up != 0 { for k in 0..<Self.each { grain[p * Self.each + k].y += up; grain[p * Self.each + k].lit = -99 } }
        }
        if voice != nil {
            for i in 0..<grains { grain[i].lit = clock - 1.3 }
            return
        }
        // A third of them each step: enough for a ring that moves half a pixel in one.
        third = (third + 1) % 3
        var on = 0
        defer { out = on }
        for k in 0..<Self.rings where ring[k].how != 0 {
            near4[on] = SIMD4(ring[k].x, ring[k].y, ring[k].r, ring[k].r - 4); on += 1
        }
        let ax = whale.fluke.x + slid, ay = whale.fluke.y + sunk, bx = whale.fin.x + slid, by = whale.fin.y + sunk
        var i = third
        while i < grains {
            let x = grain[i].x, y = grain[i].y
            for k in 0..<on {
                let r = near4[k]
                let dx = x - r.x, dy = y - r.y, d = dx * dx + dy * dy
                if d <= r.z * r.z && (r.w < 0 || d > r.w * r.w) { grain[i].lit = clock }
            }
            if !answered && ((x - ax) * (x - ax) + (y - ay) * (y - ay) < 50 || (x - bx) * (x - bx) + (y - by) * (y - by) < 50) { grain[i].lit = clock }
            i += 3
        }
    }

    private func movePieces(_ dt: Float, slide: Float, eager: Float) {
        for s in 0..<Self.slots {
            if drift[s].id < 0 {
                if s >= 7 || answered || (voice != nil && s > 1) { continue }
                drift[s].wait -= dt * (0.7 + 0.8 * eager)
                if drift[s].wait > 0 { continue }
                var id: Int
                if s < 2 { id = Self.farOrder[nextFar % Self.farOrder.count]; nextFar += 1 }
                else { id = Self.order[next % Self.order.count]; next += 1 }
                // Two that stand side by side would close the stage, so one waits its turn.
                if s >= 2 && s < 7 && crowded(Float(cols + 2)) { drift[s].wait = 0.8; next -= 1; id = -1; continue }
                let tall = Float(Self.shape[id].z)
                let stands = id == Piece.kelp || id == Piece.pen
                let y = stands ? 69 - tall : 32 + chance() * max(68 - 33 - tall, 0)
                drift[s] = Drift(id: id, x: Float(cols + 2) + slid * Self.pace(s), y: y + sunk * Self.pace(s), phase: chance() * 6, flip: false, wait: 0)
                continue
            }
            let g = Self.gait[drift[s].id]
            drift[s].x += g.x * dt * (s < 2 ? 0.6 : 1)
            drift[s].y += g.y * dt * (s < 2 ? 0.6 : 1)
            drift[s].phase += g.z * dt * (s < 2 ? 0.7 : 1)
            let x = drift[s].x - slid * Self.pace(s)
            // Gone off the left, or left behind above or below by a dive.
            let y = drift[s].y - sunk * Self.pace(s)
            if x < -Float(Self.shape[drift[s].id].y) - 2 || y > 71 || y < 29 - Float(Self.shape[drift[s].id].z) {
                drift[s].id = -1
                drift[s].wait = s < 2 ? 1.5 + chance() * 2.5 : 0.4 + chance() * 1.8
            }
        }
    }
    /// How fast each slot goes past, of the water's own speed.
    private static func pace(_ s: Int) -> Float { s < 2 ? 0.6 : s == 7 ? 1.7 : 1 }
    private func crowded(_ x: Float) -> Bool {
        for s in 2..<7 where drift[s].id >= 0 {
            if drift[s].x - slid + Float(Self.shape[drift[s].id].y) > x - 28 { return true }
        }
        return false
    }

    private func moveShoal(_ dt: Float, eager: Float) {
        let t = clock - wreathAt
        let netted = t < Self.wreathSeconds
        if !netted {
            // The ring's edge turns each fish as it gets to it, so the turn runs through the shoal.
            for k in 0..<Self.rings where ring[k].how > 1 {
                let c = SIMD2(shoal.x - ring[k].x, shoal.y - ring[k].y)
                let back = ring[k].r - simd_length(c)
                if back < -26 || back > 26 { continue }
                for i in 0..<many where fish[i].turnAt < clock {
                    let dx = c.x + fish[i].x, dy = c.y + fish[i].y
                    let b = ring[k].r - (dx * dx + dy * dy).squareRoot()
                    if b >= 0 && b < 1.6 { fish[i].turnAt = clock + 0.5; fish[i].want += .pi }
                }
            }
            var way: Float = 0
            for i in 0..<many { way += cos(fish[i].yaw) }
            shoal.x += (way / Float(many) * 9 + 6) * dt
            if shoal.x - slid < -26 && !answered {
                gather(at: [Float(cols) + 24 + slid, 40 + chance() * 20 + sunk], count: 11 + Int(eager * 7))
            }
        }
        for i in 0..<many {
            if netted {
                // Drawn in, and round and round in three tiers.
                let a = Float(i) * 2.094395 + Float(i / 3) * 0.7 + t * 3.4 + Float(i % 3)
                let k = min(dt * 5, 1), tier = Float(i / 3) - 1
                fish[i].x += (cos(a) * (8.5 - abs(tier) * 1.5) - fish[i].x) * k
                fish[i].y += (sin(a) * 1.6 + tier * 4.6 - fish[i].y) * k
                fish[i].yaw = a + .pi / 2; fish[i].want = (fish[i].yaw / .pi).rounded() * .pi
            } else {
                fish[i].yaw += (fish[i].want - fish[i].yaw) * min(dt * 7, 1)
                if t < Self.wreathSeconds + 1.5 { fish[i].x += fish[i].x * dt * 0.7; fish[i].y += fish[i].y * dt * 0.25 }
            }
        }
    }

    // MARK: Painting

    /// Writes its part of the field at `at`, and the grid at `grid`.
    func write(into f: UnsafeMutablePointer<Float>, at: Int, grid: Int) {
        let h = f + at
        memset(h, 0, Self.size * 4)
        h[0] = (clock * 9).rounded(.down)
        h[1] = life
        if voice != nil { h[2] = Float(cols); h[3] = 2 }
        h[4] = dawn
        let b = clock - blowAt
        if b < 90 {
            h[5] = foot.x.rounded(); h[6] = foot.y.rounded()
            h[7] = min(max((b - 0.10) / 0.26, 0), 1)
            // It hangs, thins, and the next breath renews it.
            let hang = b < 7 ? 1 : max(1 - (b - 7) / 1.6, 0)
            h[8] = hang
        }
        for i in 0..<Self.rings where ring[i].how != 0 {
            let o = Self.ringAt + i * 4
            h[o] = (ring[i].x - slid).rounded(); h[o + 1] = (ring[i].y - sunk).rounded()
            h[o + 2] = ring[i].r.rounded(.down); h[o + 3] = Float(ring[i].how == 0 ? 0 : ring[i].how + ring[i].dir * 4)
        }
        for s in 0..<Self.slots where drift[s].id >= 0 && life > 0.05 {
            let o = Self.driftAt + s * 4, id = drift[s].id
            let frames = Int(Self.shape[id].x)
            h[o] = Float(id + 1 + (Int(drift[s].phase) % frames) * 32)
            h[o + 1] = (drift[s].x - slid * Self.pace(s)).rounded(); h[o + 2] = (drift[s].y - sunk * Self.pace(s)).rounded()
            h[o + 3] = Float((s < 2 ? 0 : s == 7 ? 2 : 1) + (drift[s].flip ? 4 : 0))
        }
        let g = f + grid
        memset(g, 0, cells * 4)
        if life > 0 {
            paintGrains(g)
            if let voice {
                paintVoice(g, voice)
            } else {
                turnEddies()
                paintThread(g, 2); paintThread(g, 0); paintThread(g, 1)
                paintShoal(g)
            }
            paintWreath(g)
        }
        if life > 0.05 { paintBubbles(g) }
        if surface < 200 { paintSurface(g); paintPours(g); paintBurst(g) }
        if b < 1 { paintBlow(g, b) }
    }

    /// One spark, dimmed near the frame's sides and foot so nothing is ever cut there.
    @inline(__always)
    private func dot(_ g: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ hue: Int, _ step: Int, front: Bool = false) {
        let row = y - Self.top
        if x < 0 || x >= cols || row < 0 || row >= Self.rows { return }
        var e = x < cols - 1 - x ? x : cols - 1 - x
        e /= 2
        if 68 - y < e { e = 68 - y }
        let s = e < 4 ? step - (4 - e) : step
        if s < 1 || e < 1 { return }
        let i = row * cols + x
        let v = Float((front ? 512 : 256) + hue * 8 + (s > 7 ? 7 : s))
        if v >= 512 || g[i] < 512 { g[i] = v }
    }
    @inline(__always)
    private func shade(_ g: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ hue: Int, _ step: Int) {
        let row = y - Self.top
        if x < 0 || x >= cols || row < 0 || row >= Self.rows || g[row * cols + x] != 0 { return }
        dot(g, x, y, hue, step)
    }
    /// Plain floats here and in what is called for every point: in a Debug build they cost a tenth of
    /// what the vectors do.
    private func line(_ g: UnsafeMutablePointer<Float>, _ ax: Float, _ ay: Float, _ bx: Float, _ by: Float, _ hue: Int, _ step: Int,
                      front: Bool = false, under: Int = 0) {
        var x = Self.whole(ax), y = Self.whole(ay)
        let x1 = Self.whole(bx), y1 = Self.whole(by)
        let dx = x1 > x ? x1 - x : x - x1, dy = y1 > y ? y - y1 : y1 - y, sx = x < x1 ? 1 : -1, sy = y < y1 ? 1 : -1
        var e = dx + dy, n = 0
        while n < 40 {
            dot(g, x, y, hue, step, front: front)
            // What hangs under a ribbon never covers its lit top where it has folded over itself.
            if under > 0 { shade(g, x, y + 1, hue > 3 ? 4 : hue + 1, step - 1) }
            if under > 1 { shade(g, x, y + 2, hue > 2 ? 4 : hue + 2, step - 2) }
            if x == x1 && y == y1 { return }
            let e2 = 2 * e
            if e2 >= dy { e += dy; x += sx }
            if e2 <= dx { e += dx; y += sy }
            n += 1
        }
    }
    @inline(__always)
    private static func whole(_ v: Float) -> Int { Int(floorf(v + 0.5)) }

    /// How far each eddy has turned and grown, worked out once a painting.
    private func turnEddies() {
        for i in 0..<Self.threads * Self.eddies where eddy[i].spin != 0 {
            let age = clock - eddy[i].born
            eddy[i].grown = (11 + 4 * (1 - expf(-age * 0.8))) * eddy[i].wide
            // The fin's water only rolls; wound any further, so short a thread would tie knots.
            eddy[i].angle = eddy[i].spin * (i / Self.eddies == 1 ? 1.9 : 4.6) * (1 - expf(-age * 0.9))
        }
    }
    /// Where the eddies have carried a place in the water by now, left in `tx`, `ty`. Each turns what is
    /// near its middle furthest and what is at its edge not at all, so a thread laid across one winds up.
    private func turned(_ x: Float, _ y: Float, thread t: Int, eddy n: Int) {
        tx = x; ty = y
        var k = n > 1 ? n - 1 : 1
        let last = n + 1 < eddyAt[t] ? n + 1 : eddyAt[t]
        while k <= last {
            if k > eddyAt[t] - Self.eddies {
                let e = eddy + (t * Self.eddies + k % Self.eddies)
                let ex = e.pointee.x, ey = e.pointee.y, wide = e.pointee.grown
                let dx = tx - ex, dy = ty - ey
                let u = 1 - (dx * dx + dy * dy) / (wide * wide)
                if u > 0 {
                    let a = e.pointee.angle * u * u
                    let c = cosf(a), s = sinf(a)
                    tx = ex + dx * c - dy * s; ty = ey + dx * s + dy * c
                }
            }
            k += 1
        }
    }

    /// A thread is a ribbon of plankton, three deep where it leaves the whale and lit along its top. It
    /// thins and goes down the hour's colors as it ages, and at the end it is grains.
    private func paintThread(_ g: UnsafeMutablePointer<Float>, _ t: Int) {
        let span: Float = t == 0 ? 4.2 : 1.8
        let dim = Int((1 - life) * 5 + 0.3), head = headAt[t], from = point + t * Self.points, rings = out
        // The near thread keeps out of the way of the net.
        let aside = t == 1 && clock - wreathAt < Self.wreathSeconds ? 2 : 0
        var lx: Float = 0, ly: Float = 0, have = false
        // From the newest back, to the first one that has gone out.
        var k = 1
        while k <= Self.points {
            var i = head - k
            if i < 0 { i += Self.points }
            k += 1
            let p = from + i
            let age = clock - p.pointee.born, u = age / span
            if u >= 1 || p.pointee.born < 0 { break }
            turned(p.pointee.x, p.pointee.y, thread: t, eddy: p.pointee.eddy)
            let x = tx - slid, y = ty - sunk
            let hue = u < 0.08 ? 0 : u < 0.24 ? 1 : u < 0.46 ? 2 : u < 0.72 ? 3 : 4
            let step = (u < 0.12 ? 5 : u < 0.46 ? 4 : u < 0.80 ? 3 : 2) - (t == 2 ? 1 : 0) - dim - aside
            // A ring going by lights it again for a moment.
            var bright = step
            for r in 0..<rings {
                let dx = x + slid - near4[r].x, dy = y + sunk - near4[r].y, back = near4[r].z - (dx * dx + dy * dy).squareRoot()
                if back >= 0 && back < 16 { bright = step + (back < 6 ? 2 : 1); break }
            }
            let lit = min(bright, 6)
            if step < 1 { have = false; continue }
            // The last of it comes apart: runs with longer and longer gaps.
            if u > 0.74 && Float(i % 7) > (1 - u) * 24 { have = false; continue }
            // Where a thread was let go it runs to a point.
            let deep = min(u < 0.30 ? 2 : u < 0.62 ? 1 : 0, going[t] ? 2 : k / 4)
            let far = (x - lx) * (x - lx) + (y - ly) * (y - ly) > 160
            // Past half its life it is loose plankton, a grain here and there, never a drawn line.
            if u > 0.5 { if i % 5 == 0 { dot(g, Self.whole(x), Self.whole(y), hue, lit); dot(g, Self.whole(x) + 1, Self.whole(y), hue, lit - 1) }; have = false; continue }
            if have && !far { line(g, x, y, lx, ly, hue, lit, under: deep) }
            else { dot(g, Self.whole(x), Self.whole(y), hue, lit) }
            lx = x; ly = y; have = !p.pointee.start
        }
    }

    private func paintGrains(_ g: UnsafeMutablePointer<Float>) {
        for i in 0..<grains where clock - grain[i].lit < 2.8 {
            let age = clock - grain[i].lit
            let step = (age < 0.16 ? 6 : age < 0.5 ? 5 : age < 1.1 ? 4 : age < 1.9 ? 3 : 2) - Int((1 - life) * 5 + 0.3)
            if step < 1 { continue }
            let hue = age < 0.5 ? 1 : age < 1.5 ? 2 : 3
            let x = Int((grain[i].x - slid).rounded()), y = Int((grain[i].y - sunk).rounded())
            if !grain[i].big { continue }
            dot(g, x, y, hue, step)
            // Each has a body, and a wisp that lies along the drift.
            dot(g, x + 1, y, hue, step - 1); dot(g, x - 1, y + (i % 8 == 0 ? 1 : 0), hue + 1, step - 2)
        }
    }

    /// The voice's light at a place, as the shader has it (wd_voice).
    private func heard(_ x: Float, _ y: Float) -> Int {
        var best = 0
        for k in 0..<Self.rings where ring[k].how != 0 {
            let dx = x + slid - ring[k].x, dy = y + sunk - ring[k].y
            let d = (dx * dx + dy * dy).squareRoot(), back = ring[k].r - d
            if back < 0 { continue }
            let w: Float = ring[k].how == 1 ? 0.4 : ring[k].how == 2 ? 1 : 1.4
            var l = back < 5 ? 4 : back < 17 * w ? 3 : back < 38 * w ? 2 : back < 66 * w ? 1 : 0
            if d > 84 { l -= 1 }
            if l > best { best = l }
        }
        return best
    }

    /// Small silver fish, each a few pixels: from the side, turning, and edge on, where they flash.
    private func paintShoal(_ g: UnsafeMutablePointer<Float>) {
        let t = clock - wreathAt, netted = t < Self.wreathSeconds
        for i in 0..<many {
            let fx = shoal.x + fish[i].x - slid
            let fy = shoal.y + fish[i].y - sunk + sin(clock * 2.1 + Float(i) * 1.3) * 0.7
            if fx < -4 || fx > Float(cols + 4) { continue }
            var l = heard(fx, fy)
            if netted { l = max(l, t < 0.12 ? 1 : t < 0.25 ? 2 : 4) }
            l -= Int((1 - life) * 5 + 0.3)
            if l <= 0 { continue }
            let x = Int(fx.rounded()), y = Int(fy.rounded())
            let c = cos(fish[i].yaw), side = c >= 0 ? 1 : -1
            let back = l + 1, belly = l + 2 + (l > 3 ? 1 : 0)
            let front = netted && cos(fish[i].yaw) < 0
            if abs(c) < 0.34 {
                dot(g, x, y - 1, 6, back + 1, front: front); dot(g, x, y, 5, belly + 1, front: front)
                if fish[i].near { dot(g, x, y + 1, 5, belly, front: front) }
            } else if abs(c) < 0.75 && !netted {
                dot(g, x, y, 5, belly + 1, front: front); dot(g, x + side, y, 5, belly, front: front)
                if fish[i].near { dot(g, x, y - 1, 6, back, front: front); dot(g, x - side, y, 6, back - 1, front: front) }
            } else if fish[i].near && !netted {
                dot(g, x - 1, y - 1, 6, back, front: front); dot(g, x, y - 1, 6, back, front: front); dot(g, x + side, y - 1, 6, back - 1, front: front)
                dot(g, x - side, y, 5, belly - 1, front: front); dot(g, x, y, 5, belly, front: front); dot(g, x + side, y, 5, belly, front: front); dot(g, x + side * 2, y, 6, back, front: front)
                dot(g, x - side * 3, y - 1, 6, back - 1, front: front); dot(g, x - side * 2, y, 6, back - 1, front: front); dot(g, x - side * 3, y + 1, 6, back - 1, front: front)
            } else {
                dot(g, x - side, y, 6, back - 1, front: front); dot(g, x, y, 6, back, front: front); dot(g, x + side, y, 5, belly - 1, front: front)
            }
        }
    }

    /// A bubble: a point, a pair, or a small ring with its light at the upper left.
    private func bub(_ g: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ size: Int, _ step: Int, front: Bool) {
        switch size {
        case 1: dot(g, x, y, 1, step, front: front)
        case 2:
            dot(g, x, y, 0, step + 1, front: front); dot(g, x + 1, y, 1, step, front: front)
            dot(g, x, y + 1, 1, step, front: front); dot(g, x + 1, y + 1, 2, step - 1, front: front)
        default:
            dot(g, x, y - 1, 0, step + 1, front: front); dot(g, x - 1, y, 0, step + 1, front: front)
            dot(g, x + 1, y - 1, 1, step, front: front); dot(g, x - 1, y + 1, 1, step, front: front)
            dot(g, x + 2, y, 2, step - 1, front: front); dot(g, x + 2, y + 1, 2, step - 1, front: front)
            dot(g, x, y + 2, 2, step - 1, front: front); dot(g, x + 1, y + 2, 2, step - 1, front: front)
        }
    }
    private func paintBubbles(_ g: UnsafeMutablePointer<Float>) {
        for i in 0..<Self.bubbles {
            let age = clock - bubble[i].born
            if age < 0 || age > bubble[i].life { continue }
            let u = age / bubble[i].life
            let y = bubble[i].y - sunk - age * (10 + Float(bubble[i].size) * 4)
            let x = bubble[i].x - slid + sin(age * 5 + Float(i)) * 1.2
            bub(g, Int(x.rounded()), Int(y.rounded()), u < 0.12 ? 1 : bubble[i].size, u > 0.85 ? 2 : u > 0.65 ? 3 : 4, front: bubble[i].front)
        }
    }

    /// The spiral of bubbles: two and a half turns that climb round the shoal, near side over far.
    private func paintWreath(_ g: UnsafeMutablePointer<Float>) {
        let t = clock - wreathAt
        if t > Self.wreathSeconds + 0.5 { return }
        let c = shoal - SIMD2(slid, sunk)
        let out = max(t - Self.wreathSeconds + 0.35, 0)
        for k in 0..<42 {
            let age = t - Float(k) * 0.016
            if age < 0 { break }
            let f = Float(k) / 41
            let a = f * 15.7 + 0.6 + t * 2.2
            let r = (17.5 - 5.5 * f) * min(0.55 + age * 1.5, 1) + out * 8
            let y = c.y + 15 - f * 29 - out * out * 60 + sin(a) * 2.8
            let near = sin(a) > 0
            let x = Int((c.x + cos(a) * r).rounded())
            let step = (near ? 6 : 4) - Int(out * 8) - (age < 0.05 ? 1 : 0) - Int((1 - life) * 7)
            if step < 1 { continue }
            bub(g, x, Int(y.rounded()), near ? (k % 3 == 0 ? 3 : 2) : (k % 3 == 0 ? 2 : 1), step, front: near)
        }
    }

    // MARK: The surface

    /// The light that touches the water by the whale: short broken glints, never a line. They are flung
    /// wide by the burst and come to rest.
    private func paintSurface(_ g: UnsafeMutablePointer<Float>) {
        let since = clock - calmAt
        let calm = calmAt < 0 ? 0 : min(max(since / 1.0, 0), 1)
        let settled = clock - blowAt
        // After the pose has held a while the water goes on moving, slowly.
        let drift = calmAt > 0 && blowAt > 0 ? max(settled - 1.4, 0) : 0
        let lay: [(Float, Int, Int, Int)] = Self.glints
        for i in 0..<lay.count {
            let (ox, row, wide, step) = lay[i]
            let near = 0.45 + 0.55 * calm
            let swell = calm < 1 ? sin(since * 9 - abs(ox) * 0.12) * (1 - calm) * 2 : 0
            let slow = sin(drift * 0.55 + Float(i) * 1.9) - sin(Float(i) * 1.9)
            let x = Int((middle + ox * near + (drift > 0 ? slow * 2.2 : 0)).rounded())
            let y = Int((surface + swell).rounded()) + row
            var w = wide
            if drift > 0 { w += Int((sin(drift * 0.8 + Float(i) * 2.7) * 1.6).rounded()) }
            let s = calmAt < 0 ? step - 2 : calm < 1 ? step : step
            for k in 0..<max(w, 2) { dot(g, x + k, y, k == 0 || k == w - 1 ? 2 : 1, k == 0 || k == w - 1 ? s - 1 : s, front: row > 2) }
        }
    }
    /// Each glint: how far from the whale's middle, how far under the waterline, how wide, how bright.
    private static let glints: [(Float, Int, Int, Int)] = [
        (-55, 1, 6, 4), (-44, 2, 9, 5), (-61, 3, 4, 3), (-29, 4, 6, 4), (34, 1, 8, 6), (45, 2, 5, 5), (29, 3, 11, 5),
        (53, 3, 4, 3), (-10, 4, 8, 4), (13, 5, 6, 3), (60, 1, 3, 3),
    ]

    /// Water running off it in the air: from each point a lit strand that falls and parts into drops.
    private func paintPours(_ g: UnsafeMutablePointer<Float>) {
        for i in 0..<Self.pours {
            var last = SIMD2<Float>(0, 0), have = false
            for k in 0..<Self.drops {
                let n = (dropAt[i] + k) % Self.drops
                let d = drop[i * Self.drops + n]
                let t = clock - d.born
                if t > 0.75 || d.born < 0 { have = false; continue }
                let p = SIMD2(d.x + d.vx * t, d.y + d.vy * t + 95 * t * t)
                defer { last = p; have = true }
                if p.y > surface + 1 || (have && last.y > surface + 1) { continue }
                let step = t < 0.10 ? 7 : t < 0.28 ? 6 : t < 0.46 ? 5 : 4
                let hue = t < 0.10 ? 5 : t < 0.30 ? 0 : t < 0.50 ? 1 : 2
                if t > 0.34 && n % 3 != 0 { continue }
                if have && t < 0.34 { line(g, last.x, last.y, p.x, p.y, hue, step, front: true) }
                else { dot(g, Int(p.x.rounded()), Int(p.y.rounded()), hue, step, front: true); dot(g, Int(p.x.rounded()), Int(p.y.rounded()) + 1, hue, step - 1, front: true) }
            }
        }
    }

    /// The burst: water thrown up and out from both ends of what broke the surface, a solid wall at
    /// its foot that parts into fingers as it climbs, hangs, and falls back in on itself.
    private func paintBurst(_ g: UnsafeMutablePointer<Float>) {
        let t = clock - burstAt
        if t > 0.80 { return }
        let pull: Float = 205
        for j in 0..<38 {
            let side: Float = j % 2 == 0 ? 1 : -1, n = j / 2
            let f = Float(n) / 18
            // Tallest a little way out from the middle, with every third and fourth finger short.
            let tall = 1 - 1.35 * (f - 0.22) * (f - 0.22) - ((n + (side > 0 ? 0 : 2)) % 3 == 1 ? 0.13 : n % 4 == 2 ? 0.07 : 0)
            let up = (side > 0 ? 100 : 88) * tall * burstHigh, out = side * (1 + 34 * f * f + 6 * f) * burstHigh
            let x0 = burstX + side * (burstWide * 0.26 + f * (burstHigh > 0.8 ? 33 : 12))
            let late = 0.03 * f + (n % 3 == 0 ? 0.02 : 0)
            var last = SIMD2<Float>(0, 0), have = false
            for k in 0..<9 {
                let a = t - late - Float(k) * 0.030
                if a < 0 { break }
                let p = SIMD2(x0 + out * a, surface - up * a + pull * a * a / 2)
                defer { last = p; have = true }
                if !have || p.y > surface + 1 || last.y > surface + 1 { continue }
                // The top of a finger is the brightest, its foot the deepest, and it parts from the foot,
                // until only every other one has a drop left to fall.
                if a > 0.40 && k > 4 { continue }
                if a > 0.52 && (k > 2 || n % 2 == 1) { continue }
                if a > 0.68 { continue }
                let tired = a > 0.56 ? 1 : 0
                let step = (k < 2 ? 7 : k < 4 ? 6 : k < 6 ? 5 : 4) - tired
                let hue = k < 2 ? 5 : k < 4 ? 0 : k < 6 ? 2 : 3
                line(g, last.x, last.y, p.x, p.y, hue, step, front: true)
                if a < 0.60 { line(g, last.x + side, last.y, p.x + side, p.y, hue, step, front: true) }
            }
            // The wall at its foot, solid while it is still going up.
            if t > late && t < 0.34 {
                let h = min(up * (t - late) - pull * (t - late) * (t - late) / 2, 26) * (0.80 - t)
                let x = Self.whole(x0 + out * (t - late) * 0.5), top = Self.whole(surface - h)
                var y = Self.whole(surface)
                while y > top && h > 0 {
                    let low = Float(y) > surface - h * 0.36
                    fill(g, x, y, low ? 4 : 3, low ? 3 : 4); fill(g, x + Int(side), y, low ? 4 : 3, low ? 3 : 4); y -= 1
                }
            }
        }
    }
    /// A pixel of the wall, where no finger is.
    @inline(__always)
    private func fill(_ g: UnsafeMutablePointer<Float>, _ x: Int, _ y: Int, _ hue: Int, _ step: Int) {
        let row = y - Self.top
        if x < 0 || x >= cols || row < 0 || row >= Self.rows || g[row * cols + x] >= 512 { return }
        dot(g, x, y, hue, step, front: true)
    }

    /// The blow: a short bushy plume, gone as the arch comes out of it.
    private func paintBlow(_ g: UnsafeMutablePointer<Float>, _ t: Float) {
        if t > 0.30 { return }
        // The oldest of it first, so the newest and brightest lies on top.
        for k in stride(from: 6, through: 0, by: -1) {
            for j in 0..<9 {
                if t > 0.24 && (j * 3 + k) % 4 != 0 { continue }
                let lean = (Float(j) - 3.0) * 0.105
                let a = t - Float(k) * 0.022 - Float(j % 3) * 0.012
                if a < 0 { continue }
                let r = 21 * (1 - expf(-a * 9)) * (1 - 0.085 * abs(Float(j) - 3.6)) * (j % 2 == 0 ? 1 : 0.86)
                let x = Self.whole(foot.x + sinf(lean) * r + a * 6), y = Self.whole(foot.y - cosf(lean) * r + a * a * 14)
                let step = (k < 2 ? 7 : k < 4 ? 6 : 5) - Int(max(t - 0.18, 0) * 16)
                let hue = k < 2 ? 5 : k < 4 ? 0 : 2
                dot(g, x, y, hue, step); dot(g, x + 1, y, hue, step); dot(g, x, y + 1, hue, step); dot(g, x + 1, y + 1, hue, step)
            }
        }
    }

    // MARK: At rest

    /// The deep as it is when the ending has settled, for Reduce Motion.
    func rest(surface row: Float, middle x: Float, blowhole: SIMD2<Float>) {
        clock = 20; answered = true; life = 0; dawn = 1
        surface = row; middle = x; calmAt = 17; blowAt = 19; foot = blowhole; burstAt = -99
        for i in 0..<Self.rings { ring[i].how = 0 }
    }
}
