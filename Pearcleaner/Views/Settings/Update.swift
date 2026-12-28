//  Modified by oldwinter for the unofficial build to offer manual downloads only.
//
//  Update.swift
//  Pearcleaner
//
//  Created by Alin Lupascu on 11/5/23.
//

import SwiftUI
import AlinFoundation

enum ForkRelease {
    static let serviceNamespace = "com.github.oldwinter.Pearcleaner"
    static let urlScheme = "pear-ow"
    static let repository = URL(string: "https://github.com/oldwinter/Pearcleaner")!
    static let downloads = repository.appendingPathComponent("releases")
    static let feedback = repository.appendingPathComponent("pulls")
    static let label = "Unofficial oldwinter build \(Bundle.main.version)-ow.1"
}

struct UpdateSettingsTab: View {
    var body: some View {
        VStack(spacing: 16) {
            Text(ForkRelease.label).font(.title2)
            Text("Download updates manually from the oldwinter fork. The Homebrew cask distributes the original app.")
            Link("View fork releases", destination: ForkRelease.downloads)
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}
