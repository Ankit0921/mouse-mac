import ServiceManagement
import SwiftUI

/// The menu bar panel: everything there is to set.
struct PanelView: View {
    @ObservedObject private var settings = Settings.shared
    @State private var permitted = ScreenCapture.permitted
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var tiles: [Material: NSImage] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Glint").font(.title3.weight(.semibold))
                Spacer()
                Toggle("Glint", isOn: $settings.enabled).toggleStyle(.switch).labelsHidden()
            }

            HStack(spacing: 8) {
                ForEach(Material.allCases) { material in
                    Button { settings.material = material } label: { tile(material) }.buttonStyle(.plain)
                }
            }

            if settings.material == .glass && !permitted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Glass bends what is behind it, so it has to see the screen. Nothing is saved or sent.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Allow Screen Recording…") {
                        CGRequestScreenCaptureAccess()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    Text("Then quit Glint and open it again.").font(.caption2).foregroundStyle(.tertiary)
                }
            }

            Picker("Feel", selection: $settings.feel) {
                ForEach(Feel.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()

            HStack(spacing: 8) {
                Image(systemName: "cursorarrow").font(.caption)
                Slider(value: $settings.scale, in: Settings.scaleRange)
                Image(systemName: "cursorarrow").font(.title3)
                Text("\(Int((settings.scale * 100).rounded()))%").font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle("Badges: muted mic, Caps Lock, copied", isOn: $settings.badges)
                Toggle("Hide while typing", isOn: $settings.hideWhileTyping)
                Toggle("Shake to find", isOn: $settings.shake)
                Toggle("Dot at the real pointer", isOn: $settings.dot)
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }
            .toggleStyle(.checkbox)

            Divider()
            HStack {
                Text("⌃⌥G on/off   ⌃⌥+ ⌃⌥− size   ⌃⌥M mic").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 304)
        .onAppear {
            ScreenCapture.recheckPermission()
            permitted = ScreenCapture.permitted
            guard tiles.isEmpty, let renderer = Engine.shared.renderer else { return }
            for material in Material.allCases { tiles[material] = Preview.tile(renderer, material) }
        }
    }

    private func tile(_ material: Material) -> some View {
        let selected = settings.material == material
        return VStack(spacing: 4) {
            Group {
                if let image = tiles[material] { Image(nsImage: image).resizable() } else { Color.gray.opacity(0.2) }
            }
            .frame(width: 62, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2.5 : 1))
            Text(material.title).font(.caption).foregroundStyle(selected ? .primary : .secondary)
        }
    }
}
