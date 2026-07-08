import SwiftUI

struct RootTabsView: View {
    var body: some View {
        TabView {
            OpeningListView()
                .tabItem { Label("train", systemImage: "graduationcap") }
            PunishListView()
                .tabItem { Label("punish", systemImage: "bolt.fill") }
            LibraryListView()
                .tabItem { Label("library", systemImage: "books.vertical") }
        }
    }
}
