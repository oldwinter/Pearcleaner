//  Modified by oldwinter for the unofficial build. This native SwiftUI GroupBox
//  replaces the prior component credited to Jordan Baird (Ice) and adapted for
//  Pearcleaner by Alin Lupascu. Only the settings views' calling convention remains.

import SwiftUI

struct PearGroupBox<Title: View, Items: View>: View {
    @ViewBuilder var header: () -> Title
    @ViewBuilder var content: () -> Items

    var body: some View {
        GroupBox(content: content, label: header)
    }
}
