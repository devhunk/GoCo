import SwiftUI

extension MusicProvider {
    var shortName: String {
        if let descriptor = PluginSourceDirectory.shared.descriptor(for: self), !isBuiltIn {
            return descriptor.shortName
        }
        switch self {
        case .netease: return "网易云"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗"
        case .qishui: return "汽水"
        case .bilibili: return "B 站"
        case .bodian: return "波点"
        default: return name
        }
    }

    /// The platform's mark with a plus, drawn in the player controls' line style.
    /// Returns nil when no custom asset exists so callers can fall back to an SF Symbol.
    var addToPlaylistAssetIcon: String? {
        switch self {
        case .netease: return "PlaylistAddNetease"
        case .qq: return "PlaylistAddQQ"
        case .kugou: return "PlaylistAddKugou"
        case .qishui: return "PlaylistAddQishui"
        case .bodian: return "PlaylistAddBodian"
        default: return nil
        }
    }

    /// Four related tones from the platform's icon, for its generated mix covers.
    var palette: [Color] {
        func rgb(_ value: UInt32) -> Color {
            Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
        }
        if let pluginPalette = PluginSourceDirectory.shared.descriptor(for: self)?.palette, !pluginPalette.isEmpty {
            let colors = pluginPalette.compactMap { value -> Color? in
                let hex = value.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                guard let number = UInt32(hex, radix: 16) else { return nil }
                return rgb(number)
            }
            if colors.count >= 4 { return Array(colors.prefix(4)) }
        }
        switch self {
        case .netease: return [0xFF2600, 0xFF8A7A, 0xD4142A, 0xFFB3AE].map(rgb)
        case .qq: return [0x12B86E, 0xF5CC1B, 0x0B8F72, 0x8ED65A].map(rgb)
        case .kugou: return [0x0062FF, 0x5FB2FF, 0x0040C2, 0x8FB4FF].map(rgb)
        case .qishui: return [0x18A83A, 0x9AD03A, 0x0B2A1C, 0x22B3A0].map(rgb)
        case .bilibili: return [0xFB7299, 0xFF9BB8, 0xE35680, 0x00AEEC].map(rgb)
        case .bodian: return [0x05C995, 0x3FD9B4, 0x067A63, 0x7FE3C6].map(rgb)
        default:
            return [0x0EA591, 0x2DD4BF, 0x0A8073, 0x5EEAD4].map(rgb)
        }
    }
}
