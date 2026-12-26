import UIKit
import ReplayKit

/// ReplayKit owns consent and has no public cancellation callback.
/// Cancelling its panel leaves the home screen ready to retry or cancel locally.
final class SystemBroadcastPicker {
  private let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))

  // Signing tools can rewrite both the host and extension identifiers.
  // Only offer the upload service actually embedded in this copy of Osu.
  static func broadcastID(in host: Bundle) -> String? {
    guard let parent = host.bundleIdentifier,
          let plugins = host.builtInPlugInsURL,
          let service = Bundle(url: plugins.appendingPathComponent("MimiBroadcast.appex")),
          let id = service.bundleIdentifier,
          id.hasPrefix(parent + "."),
          let extensionInfo = service.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
          extensionInfo["NSExtensionPointIdentifier"] as? String == "com.apple.broadcast-services-upload" else { return nil }
    return id
  }
  var isAvailable: Bool { picker.preferredExtension != nil }

  func attach(to view: UIView) {
    picker.preferredExtension = Self.broadcastID(in: .main)
    picker.showsMicrophoneButton = false
    picker.alpha = 0.01
    picker.isUserInteractionEnabled = false
    picker.accessibilityElementsHidden = true
    view.insertSubview(picker, at: 0)
  }

  func present() -> Bool {
    guard isAvailable, picker.window != nil, let button = picker.subviews.compactMap({ $0 as? UIButton }).first else { return false }
    // Forward to the public UIKit control, without private ReplayKit selectors.
    button.sendActions(for: .touchUpInside)
    return true
  }
}
