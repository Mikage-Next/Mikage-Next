// SPDX-License-Identifier: GPL-3.0-or-later
import SafariServices
import SwiftUI

/// An in-app Safari sheet (`SFSafariViewController`) for opening a web page
/// without leaving Mikage.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
