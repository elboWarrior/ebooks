import SwiftUI

struct ImageConsentSheet: View {
    let urls: [URL]
    let filename: String
    let keepOffline: () -> Void
    let download: () -> Void

    private var hosts: [String] { Set(urls.compactMap(\.host)).sorted() }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(urls.count == 1 ? "Download 1 online image?" : "Download \(urls.count) online images?")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(filename).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).help(filename)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(hosts.count == 1
                     ? "Downloading reveals your IP address to this site. It may also be able to identify which book you opened."
                     : "Downloading reveals your IP address to these sites. They may also be able to identify which book you opened.")
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    hostList
                    ScrollView { hostList }
                }
                .frame(maxHeight: 96, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text("Images are saved in this EPUB. Your reading position and notes stay with it.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Keep Reading Offline", action: keepOffline)
                    .keyboardShortcut(.cancelAction)
                Button(urls.count == 1 ? "Download Image" : "Download Images", action: download)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 406, alignment: .leading)
    }

    private var hostList: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(hosts, id: \.self) { host in
                Label {
                    Text(host).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "network").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
