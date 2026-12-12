// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit

/// The kind of screen this device has, as far as the floating button preview
/// draws it: the cutout and the corners decide where the controls can rest.
enum DeviceFamily: CaseIterable {
    /// A Home button and no cutout (iPhone 8 and older, SE).
    case homeButton
    /// The wide notch of the iPhone X to 12.
    case notch
    /// The smaller notch of the iPhone 13, 14 and 16e.
    case notch13
    /// The Dynamic Island of the 14 Pro to 17 families.
    case island
    /// The smaller Dynamic Island of the 6.3 and 6.9 inch models (iPhone 18).
    case island18
    case ipad
    /// A foldable iPhone with its inner screen open.
    case fold

    /// The family of the device running the app.
    @MainActor static var current: DeviceFamily {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first
        let window = scene?.keyWindow ?? scene?.windows.first
        let insets = window?.safeAreaInsets ?? .zero
        let bounds = scene?.screen.bounds ?? window?.bounds ?? .zero
        let long = max(bounds.width, bounds.height)
        let short = max(1, min(bounds.width, bounds.height))
        return classify(
            isPad: UIDevice.current.userInterfaceIdiom == .pad,
            model: modelIdentifier,
            sensor: max(insets.top, insets.left, insets.right),
            bottom: insets.bottom,
            aspect: long / short
        )
    }

    /// The hardware identifier, such as "iPhone17,1"; on the Simulator the
    /// model it stands in for.
    nonisolated static var modelIdentifier: String? {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !simulated.isEmpty {
            return simulated
        }
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine.isEmpty ? nil : machine
    }

    /// The numbers in "iPhone<major>,<minor>", or nil for any other identifier.
    nonisolated static func iPhoneGeneration(_ model: String?) -> (major: Int, minor: Int)? {
        guard let model, model.hasPrefix("iPhone") else { return nil }
        let parts = model.dropFirst("iPhone".count).split(separator: ",")
        guard parts.count == 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        return (major, minor)
    }

    nonisolated static func classify(isPad: Bool, model: String?, sensor: CGFloat, bottom: CGFloat, aspect: CGFloat) -> DeviceFamily {
        if isPad { return .ipad }
        let generation = iPhoneGeneration(model)
        if let generation {
            switch (generation.major, generation.minor) {
            case (19, 4):
                // iPhone Duo: the inner screen is nearly square, the outer one a phone.
                return aspect < 1.6 ? .fold : .island
            case (19, 2), (19, 3), (19, 7):
                return .island18
            default:
                break
            }
        }
        if sensor >= 59 { return .island }
        if (44...50).contains(sensor) {
            return (generation?.major ?? 0) >= 14 ? .notch13 : .notch
        }
        if bottom == 0, sensor <= 24 { return .homeButton }
        return .island
    }
}
