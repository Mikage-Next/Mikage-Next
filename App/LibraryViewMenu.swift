import SwiftUI
import UIKit
import VNCore

/// The library header's "…" button. A UIKit menu, because SwiftUI's has no way
/// on iOS 16 to show a row of icons that stays open while the layout changes.
struct LibraryViewMenu: UIViewRepresentable {
    let model: AppModel
    /// The page's own appearance; the header around the button is always dark.
    let appearance: ColorScheme
    let showScreenshots: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "ellipsis")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .title3)
            .applying(UIImage.SymbolConfiguration(weight: .medium))
        configuration.baseForegroundColor = .white
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: "View & Sort")
        button.accessibilityIdentifier = "library-view-menu"
        button.showsMenuAsPrimaryAction = true
        let coordinator = context.coordinator
        coordinator.button = button
        // Built each time it opens, so updates never replace an open menu.
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak coordinator] completion in
                completion(coordinator?.elements() ?? [])
            }
        ])
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.model = model
        context.coordinator.showScreenshots = showScreenshots
        button.overrideUserInterfaceStyle = appearance == .dark ? .dark : .light
    }

    @MainActor
    final class Coordinator {
        var model: AppModel
        var showScreenshots: () -> Void = {}
        weak var button: UIButton?

        init(model: AppModel) {
            self.model = model
        }

        func elements() -> [UIMenuElement] {
            let settings = model.settings
            let layouts = UIMenu(
                options: [.displayInline, .singleSelection],
                preferredElementSize: .small,
                children: [
                    layoutAction(
                        CoverLayout.adaptive.displayName,
                        image: UIImage(systemName: "square.grid.2x2.fill"),
                        selected: !settings.listLayout && settings.coverLayout == .adaptive
                    ) {
                        $0.listLayout = false
                        $0.coverLayout = .adaptive
                    },
                    layoutAction(
                        CoverLayout.masonry.displayName,
                        image: Self.masonryIcon,
                        selected: !settings.listLayout && settings.coverLayout == .masonry
                    ) {
                        $0.listLayout = false
                        $0.coverLayout = .masonry
                    },
                    layoutAction(
                        String(localized: "List"),
                        image: UIImage(systemName: "list.bullet"),
                        selected: settings.listLayout
                    ) {
                        $0.listLayout = true
                    }
                ]
            )
            let sorts = UIMenu(
                options: [.displayInline, .singleSelection],
                children: LibrarySort.allCases.map { sort in
                    UIAction(
                        title: sort.displayName,
                        image: Self.icon(for: sort),
                        state: settings.sort == sort ? .on : .off
                    ) { [weak self] _ in
                        self?.model.settings.sort = sort
                    }
                }
            )
            let screenshots = UIMenu(
                options: .displayInline,
                children: [
                    UIAction(
                        title: String(localized: "Screenshots"),
                        image: UIImage(systemName: "photo.on.rectangle.angled")
                    ) { [weak self] _ in
                        self?.showScreenshots()
                    }
                ]
            )
            return [layouts, sorts, screenshots]
        }

        /// An icon that changes the layout and leaves the menu open. The
        /// title is what VoiceOver reads.
        private func layoutAction(
            _ title: String,
            image: UIImage?,
            selected: Bool,
            change: @escaping (inout PlayerSettings) -> Void
        ) -> UIAction {
            UIAction(
                title: title,
                image: image,
                attributes: .keepsMenuPresented,
                state: selected ? .on : .off
            ) { [weak self] _ in
                guard let self else { return }
                var settings = self.model.settings
                change(&settings)
                self.model.settings = settings
                self.button?.contextMenuInteraction?.updateVisibleMenu { menu in
                    menu.replacingChildren(self.elements())
                }
            }
        }

        private static func icon(for sort: LibrarySort) -> UIImage? {
            // The system draws the letters of this symbol for the device's
            // languages, so an English app can get 甲乙丙.
            let inEnglish = Bundle.main.preferredLocalizations.first?.hasPrefix("en") ?? true
            return sort == .title && inEnglish ? abcIcon : UIImage(systemName: sort.symbol)
        }

        private static let abcIcon: UIImage = {
            let text = NSAttributedString(string: "abc", attributes: [
                .font: UIFont.systemFont(ofSize: 15, weight: .medium),
                .foregroundColor: UIColor.black
            ])
            let bounds = text.size()
            let size = CGSize(width: bounds.width.rounded(.up), height: bounds.height.rounded(.up))
            return UIGraphicsImageRenderer(size: size).image { _ in
                text.draw(at: .zero)
            }
            .withRenderingMode(.alwaysTemplate)
        }()

        /// Cards of different heights in two columns, drawn to match
        /// square.grid.2x2.fill. SF Symbols has no such icon.
        private static let masonryIcon: UIImage = {
            let size = CGSize(width: 18, height: 18)
            return UIGraphicsImageRenderer(size: size).image { _ in
                UIColor.black.setFill()
                for card in [
                    CGRect(x: 0.5, y: 0.5, width: 8, height: 10.4),
                    CGRect(x: 9.5, y: 0.5, width: 8, height: 5.6),
                    CGRect(x: 0.5, y: 11.9, width: 8, height: 5.6),
                    CGRect(x: 9.5, y: 7.1, width: 8, height: 10.4)
                ] {
                    UIBezierPath(roundedRect: card, cornerRadius: 1.8).fill()
                }
            }
            .withRenderingMode(.alwaysTemplate)
        }()
    }
}
