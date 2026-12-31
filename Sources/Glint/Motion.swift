import CoreGraphics

/// The drawn cursor chases the real pointer on a damped spring.
struct Spring {
    var pos = CGPoint.zero
    var vel = CGVector.zero

    /// Semi-implicit Euler, sub-stepped so a stiff spring stays stable at 60 Hz.
    mutating func step(to target: CGPoint, dt: Double, omega: Double, zeta: Double) {
        let dx = target.x - pos.x, dy = target.y - pos.y
        if dx * dx + dy * dy > 2000 * 2000 {   // the pointer was warped: don't fly across the desk
            pos = target
            vel = .zero
            return
        }
        let steps = max(1, Int((dt * omega / 0.2).rounded(.up)))
        let h = dt / Double(steps)
        for _ in 0..<steps {
            vel.dx += (omega * omega * (target.x - pos.x) - 2 * zeta * omega * vel.dx) * h
            vel.dy += (omega * omega * (target.y - pos.y) - 2 * zeta * omega * vel.dy) * h
            pos.x += vel.dx * h
            pos.y += vel.dy * h
        }
        if abs(target.x - pos.x) < 0.02, abs(target.y - pos.y) < 0.02, abs(vel.dx) < 1, abs(vel.dy) < 1 {
            pos = target   // settled: land exactly on the pointer so drawing can stop
            vel = .zero
        }
    }
}

/// Spots the "where is my cursor" wiggle: several hard left-right reversals in under a second.
struct ShakeDetector {
    static let minTravel = 60.0, window = 0.8, turnsNeeded = 4
    private var direction = 0.0
    private var travel = 0.0
    private var turns: [Double] = []

    mutating func feed(dx: Double, at time: Double) -> Bool {
        guard dx != 0 else { return false }
        let dir = dx > 0 ? 1.0 : -1.0
        if dir == direction {
            travel += abs(dx)
            return false
        }
        if travel >= Self.minTravel { turns.append(time) }
        direction = dir
        travel = abs(dx)
        turns.removeAll { time - $0 > Self.window }
        guard turns.count >= Self.turnsNeeded else { return false }
        turns.removeAll()
        return true
    }
}
