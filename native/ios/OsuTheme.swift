import UIKit

enum OsuTheme {
  private static func color(_ light: UInt32, _ dark: UInt32) -> UIColor {
    UIColor { traits in
      let rgb = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                     blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
  }
  static let background = color(0xF5F7F1, 0x0E1614)
  static let surface = color(0xFFFFFF, 0x1B2723)
  static let ink = color(0x152E25, 0xF3F7EF)
  static let muted = color(0x54665D, 0xB5C5BC)
  static let accent = color(0x205C46, 0xB9E6B9)
  static let onAccent = color(0xFFFFFF, 0x113326)
  static let soft = color(0xDFEFDB, 0x263E33)
  static let line = color(0xDAE2D8, 0x35463E)
  static let stop = color(0xA03544, 0x902E3D)
}
