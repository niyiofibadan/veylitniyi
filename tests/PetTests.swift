// The notch pets: every one crosses in its own way, always gets home, never gets
// stuck, rests most of the time, and sleeps when nobody's there. No windows.

import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok  \(what)" : "FAIL  \(what)"); if !ok { failures += 1 } }

struct Dice: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) }
}
let notch = PetActor.World(width: 269, gap: 42...227)
let frame = 1.0 / 60

print("Crossing under the notch")
var ways: [PetKind: Double] = [:]
for kind in PetKind.allCases {
    var home = true, hidden = false, slid = 0.0, jump = 0.0, seconds = 0.0
    for seed in 1...12 {
        let a = PetActor(kind, dice: Dice(s: UInt64(seed) * 7919)); a.world = notch; a.settle(); a.greet()
        var crossed = false
        for _ in 0..<(60 * 40) {
            let x = a.x, phase = a.pose.phase
            a.advance(frame)
            if a.floorDown { crossed = true; seconds += frame / 12 }
            // Behind the camera is only ever reached along the lowered strip.
            if !a.floorDown, a.x > 60, a.x < 209 { hidden = true }
            jump = max(jump, abs(a.x - x))
            if a.pose.phase == phase, a.pose.slide < 0.05, a.pose.lift < 0.05, a.pose.wing < 0.05, kind != .bunny { slid = max(slid, abs(a.x - x)) }
            if crossed, !a.floorDown { break }
        }
        if !crossed || a.floorDown || abs(a.x - 246) > 4 { home = false }
    }
    ways[kind] = seconds
    check(home, "\(kind.title) gets to the other side and the notch closes again")
    check(!hidden, "\(kind.title) is never behind the camera")
    check(jump < 5, "\(kind.title) never jumps (\(String(format: "%.1f", jump)) pt in a frame)")
    check(slid < 0.05, "\(kind.title)'s feet don't slide")
}
check(ways[.dog]! < ways[.bunny]! && ways[.bunny]! < ways[.cat]!, "the dog is quickest, the cat takes its time")
check(ways[.dog]! < ways[.wolf]! && ways[.parrot]! < ways[.penguin]!, "the wolf and the penguin are slower than the dog and the parrot")

print("An hour at home")
for kind in PetKind.allCases {
    for world in [notch, .init(width: 180, gap: nil), .init(width: 269, gap: 42...227, walks: false)] {
        let a = PetActor(kind, dice: Dice(s: 42)); a.world = world; a.settle()
        var out = false, walks = 0, was = false, busy = 0, longest = 0.0, since = 0.0, t = 0.0, odd = false, wandered = false
        while t < 3600 {
            let wait = a.pause > 0.05 ? a.pause : frame
            if a.advance(wait) { busy += 1 }
            t += wait
            if a.floorDown, !was { walks += 1; longest = max(longest, t - since); since = t }
            was = a.floorDown
            if a.x < 8 || a.x > world.width - 8 { out = true }
            if !a.x.isFinite || !a.pose.phase.isFinite || a.pose.lift < -0.8 { odd = true }
            if !world.walks, abs(a.x - 23.5) > 12 { wandered = true }
        }
        let share = Double(busy) * frame / 3600
        let place = world.gap == nil ? "without a notch" : world.walks ? "with a notch" : "not walking"
        check(!out && !odd, "\(kind.title), \(place): stays where it can be seen")
        if world.gap != nil, world.walks { check(walks > 25 && longest < 120, "\(kind.title) goes for \(walks) walks, never more than \(Int(longest)) s apart") }
        if !world.walks { check(walks == 0 && !wandered, "\(kind.title) stays home when walks are off") }
        check(share < 0.55, "\(kind.title), \(place): still for \(Int((1 - share) * 100))% of the time")
    }
}

print("Away and back")
for kind in PetKind.allCases {
    var gone = true
    let a = PetActor(kind, dice: Dice(s: 5)); a.world = notch; a.settle(); a.away = { gone }
    func run(_ s: Double) -> Int { var t = 0.0, n = 0; while t < s { let w = a.pause > 0.05 ? a.pause : frame; if a.advance(w) { n += 1 }; t += w }; return n }
    _ = run(60)
    check(a.asleep && a.pose.shut > 0.9 && !a.floorDown, "\(kind.title) falls asleep")
    check(Double(run(600)) * frame / 600 < 0.3, "\(kind.title) barely moves in its sleep")
    gone = false; _ = run(30)
    check(!a.asleep && a.pose.shut < 0.95, "\(kind.title) wakes up when you're back")
}

print("Passing through")
for kind in PetKind.allCases {
    let a = PetActor(kind, dice: Dice(s: 9)); a.world = .init(width: 257, gap: nil); a.music = true; a.visit()
    check(a.x < -15 || a.x > 272, "\(kind.title) starts out of sight")
    var t = 0.0, empty = 0.0, danced = 0.0
    while !a.finished, t < 60 {
        let x = a.x; a.advance(frame); t += frame
        if a.floorDown, a.x < 0 || a.x > 257 { empty += frame }
        if a.x == x, a.x > 60, a.x < 200 { danced += frame }
    }
    check(a.finished && !a.floorDown && (a.x < -15 || a.x > 272), "\(kind.title) walks right through in \(Int(t)) s")
    check(empty < 3 && danced > 3, "\(kind.title) dances where you can see it, and the notch isn't left open and empty")
}
let still = PetActor(.cat); still.world = notch; still.hold()
check(!still.advance(1000) && still.pose.sit == 1, "with Reduce Motion it just sits")
check(Set(PetKind.allCases.map(\.detail)).count == 6, "six pets, each with its own habits")

print("Agents")
for kind in PetKind.allCases {
    for world in [notch, .init(width: 264, gap: nil)] {
        let place = world.gap == nil ? "without a notch" : "with a notch"
        func run(_ a: PetActor, _ s: Double, _ each: () -> Void = {}) { var t = 0.0; while t < s { let w = a.pause > 0.05 ? a.pause : frame; a.advance(w); t += w; each() } }
        let left = world.gap == nil ? 17.0 : 23.5
        var home = true, looked = true, open = false, jump = 0.0
        for seed in 1...10 {
            let a = PetActor(kind, dice: Dice(s: UInt64(seed) * 31)); a.world = world; a.settle(); a.greet()
            run(a, Double(seed) * 1.7)                      // caught at any moment, crossing included
            a.feel(.waiting)
            var x = a.x; run(a, 30) { jump = max(jump, abs(a.x - x)); x = a.x }
            if abs(a.x - left) > 5 { home = false }
            var up = 0.0; run(a, 12) { up = max(up, a.pose.look); if a.floorDown { open = true } }
            if up < 0.3 { looked = false }
        }
        check(home && !open && jump < 5, "\(kind.title), \(place): comes to the left and waits there when an agent needs you")
        check(looked, "\(kind.title), \(place): and keeps looking up at you")
        func strolls(_ m: PetActor.Mood) -> Int {
            let a = PetActor(kind, dice: Dice(s: 77)); a.world = world; a.settle(); a.feel(m)
            var n = 0, side = a.x < world.width / 2; run(a, 1800) { let s = a.x < world.width / 2; if s != side { n += 1; side = s } }; return n
        }
        let calm = strolls(.calm), busy = strolls(.working)
        check(busy > calm * 5 / 4, "\(kind.title), \(place): paces while agents work (\(busy) trips, not \(calm))")
    }
    let a = PetActor(kind, dice: Dice(s: 4)); a.world = notch; a.settle(); a.advance(frame)
    a.celebrate(); var moved = 0.0; for _ in 0..<150 { a.advance(frame); moved = max(moved, abs(a.pose.squash) + abs(a.pose.wag)) }
    check(moved > 0.3, "\(kind.title) dances when an agent finishes")
    let still = PetActor(kind); still.world = notch; still.hold(); still.feel(.waiting); still.celebrate()
    check(!still.advance(10), "\(kind.title) keeps still with Reduce Motion")
}

print("Drawing")
let c = CGContext(data: nil, width: 92, height: 72, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
c.scaleBy(x: 2, y: 2); c.translateBy(x: -PetArt.box.minX, y: -PetArt.box.minY)
for kind in PetKind.allCases {
    let a = PetActor(kind, dice: Dice(s: 3)); a.world = notch; a.settle(); a.greet()
    let start = CACurrentMediaTime(); for _ in 0..<600 { a.advance(frame); c.clear(PetArt.box); PetArt.draw(kind, a.pose, in: c) }
    let ms = (CACurrentMediaTime() - start) / 600 * 1000
    check(ms < 4, "\(kind.title) takes \(String(format: "%.2f", ms)) ms a frame")
}

print(failures == 0 ? "All pet tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
