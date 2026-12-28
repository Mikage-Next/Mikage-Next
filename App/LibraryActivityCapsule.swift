import SwiftUI

/// What the library is busy with, shown in its header.
enum LibraryActivity: Equatable {
    case scanning
    case importing
    case readingArchive

    var title: LocalizedStringKey {
        switch self {
        case .scanning: return "Updating…"
        case .importing: return "Copying game files…"
        case .readingArchive: return "Reading archive…"
        }
    }
}

/// The line under the library title: the game count, which a small capsule
/// takes over while the library is busy. The capsule grows out of the line,
/// ends on a checkmark and shrinks back. It never changes the header's height.
struct LibraryActivityLine<Count: View>: View {
    let activity: LibraryActivity?
    @ViewBuilder let count: Count

    private enum Phase: Hashable {
        case hidden
        case busy(LibraryActivity)
        case done
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.hidden
    @State private var shownAt = Date.distantPast

    var body: some View {
        count
            .opacity(phase == .hidden ? 1 : 0)
            .overlay(alignment: .leading) {
                if phase != .hidden {
                    capsule.transition(growing(from: 0.4, anchor: .leading))
                }
            }
            .task(id: activity) { await follow() }
    }

    private var capsule: some View {
        HStack(spacing: 6) {
            ZStack {
                if phase == .done {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .transition(growing(from: 0.1, anchor: .center))
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                        .transition(.opacity)
                }
            }
            .frame(width: 14, height: 14)
            Text(title)
                .id(phase)
                .transition(.opacity)
        }
        .font(.footnote.weight(.semibold))
        .padding(.horizontal, 10)
        .frame(height: 26)
        .nativeGlassCapsule()
        .fixedSize()
        // Its text, not its edge, lines up near the title.
        .offset(x: -4)
    }

    private func growing(from scale: CGFloat, anchor: UnitPoint) -> AnyTransition {
        if reduceMotion { return AnyTransition.opacity }
        return AnyTransition.scale(scale: scale, anchor: anchor).combined(with: AnyTransition.opacity)
    }

    private var title: LocalizedStringKey {
        if case .busy(let activity) = phase { return activity.title }
        return "Updated"
    }

    private func follow() async {
        if let activity {
            // Most scans on returning to Mikage are over before anyone could
            // read about them.
            if activity == .scanning, phase == .hidden {
                guard await pause(0.6) else { return }
            }
            if phase == .hidden { shownAt = Date() }
            show(.busy(activity))
            return
        }
        guard case .busy(let last) = phase else {
            if phase == .done {
                guard await pause(0.9) else { return }
                show(.hidden)
            }
            return
        }
        // Long enough to see, however soon the work ended.
        guard await pause(0.8 - Date().timeIntervalSince(shownAt)) else { return }
        // Reading an archive ends in a question, not in a changed library.
        if last != .readingArchive {
            show(.done)
            guard await pause(0.9) else { return }
        }
        show(.hidden)
    }

    private func show(_ next: Phase) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.74)) {
            phase = next
        }
    }

    /// False when the activity changed meanwhile, which starts `follow` anew.
    private func pause(_ seconds: TimeInterval) async -> Bool {
        guard seconds > 0 else { return !Task.isCancelled }
        do {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return true
        } catch {
            return false
        }
    }
}
