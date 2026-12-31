import Combine
import Foundation

enum Material: Int, CaseIterable, Identifiable {
    case glass, metal, ink, clay
    var id: Int { rawValue }
    var title: String { ["Glass", "Metal", "Ink", "Clay"][rawValue] }
}

enum Feel: Int, CaseIterable, Identifiable {
    case crisp, smooth, liquid
    var id: Int { rawValue }
    var title: String { ["Crisp", "Smooth", "Liquid"][rawValue] }

    /// Spring frequency (rad/s), damping ratio, and how far the shape stretches while it catches up.
    var spring: (omega: Double, zeta: Double, stretch: Double) {
        [(80, 1.0, 0.10), (40, 0.9, 0.24), (28, 0.72, 0.48)][rawValue]
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    static let scaleRange = 0.5...3.0
    private let store = UserDefaults.standard

    /// Not saved: the app always starts switched on.
    @Published var enabled = true
    @Published var material: Material { didSet { store.set(material.rawValue, forKey: "material") } }
    @Published var feel: Feel { didSet { store.set(feel.rawValue, forKey: "feel") } }
    @Published var scale: Double { didSet { store.set(scale, forKey: "scale") } }
    @Published var badges: Bool { didSet { store.set(badges, forKey: "badges") } }
    @Published var hideWhileTyping: Bool { didSet { store.set(hideWhileTyping, forKey: "hideWhileTyping") } }
    @Published var dot: Bool { didSet { store.set(dot, forKey: "dot") } }
    @Published var shake: Bool { didSet { store.set(shake, forKey: "shake") } }

    private init() {
        store.register(defaults: ["feel": Feel.liquid.rawValue, "scale": 1.0, "badges": true, "hideWhileTyping": true, "shake": true])
        material = Material(rawValue: store.integer(forKey: "material")) ?? .glass
        feel = Feel(rawValue: store.integer(forKey: "feel")) ?? .liquid
        scale = min(max(store.double(forKey: "scale"), Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        badges = store.bool(forKey: "badges")
        hideWhileTyping = store.bool(forKey: "hideWhileTyping")
        dot = store.bool(forKey: "dot")
        shake = store.bool(forKey: "shake")
    }

    func nudgeScale(_ delta: Double) {
        scale = min(max(scale + delta, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
    }
}
