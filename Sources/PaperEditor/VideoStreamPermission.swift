import PaperEngine
import PaperHost
import PaperModel
import SwiftUI

/// Freeze the addresses when opening the sheet. A changing cable must not substitute
/// a different address between the person reading it and pressing Allow.
struct VideoStreamPermission: View {
    let store: DocumentStore
    let layer: Layer
    @State private var review: Review?
    @State private var viewerMissing = false

    private struct Review: Identifiable {
        let host: PrototypeHost
        let sources: [String]
        var id: ObjectIdentifier { ObjectIdentifier(host) }

        init(host: PrototypeHost, layer: LayerID) {
            self.host = host
            var found = Set(host.videoStreams.sources)
            if let id = host.runtime.resolvedLayer(layer)?.id {
                func visit(_ node: ResolvedLayer) {
                    if node.id == id {
                        let source = node.value(.video).textValue
                        if VideoStream.isSource(source) { found.insert(source) }
                    }
                    for child in node.children { visit(child) }
                }
                visit(host.runtime.resolved)
            }
            sources = found.sorted()
        }
    }

    var body: some View {
        if store.document.graph.nodes.contains(where: { $0.kind == "origamiVideoStream" })
            || store.runningViewers.last?.host.videoStreams.sources.isEmpty == false {
            Button("Review Streams…") {
                if let host = store.runningViewers.last?.host {
                    review = Review(host: host, layer: layer.id)
                } else {
                    viewerMissing = true
                }
            }
            .alert("Open the Viewer to review streams.", isPresented: $viewerMissing) {}
            .sheet(item: $review) { review in
                let access = review.host.videoStreams
                VStack(alignment: .leading, spacing: 12) {
                    Text("Video Streams").font(.headline)
                    Text("Allow only streams you trust. The player can follow redirects and load media from other addresses. Permission lasts only in this Viewer.")
                        .fixedSize(horizontal: false, vertical: true)
                    if review.sources.isEmpty {
                        Text("No stream is connected to this view in the Viewer.").foregroundStyle(.secondary)
                    } else {
                        List(review.sources, id: \.self) { source in
                            if let url = access.candidate(source) {
                                let allowed = access.url(for: source, playingVideo: true) != nil
                                HStack {
                                    Text(verbatim: url.absoluteString).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                    Button(allowed ? "Revoke Access" : "Allow Stream") {
                                        review.host.setStreamAllowed(!allowed, for: source)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            } else {
                                Text("This address is blocked. Enter a public HTTPS address without credentials in Video Stream.")
                            }
                        }
                        .frame(height: 200)
                    }
                    HStack {
                        Spacer()
                        Button("Done") { self.review = nil }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20)
                .frame(width: 480)
            }
        }
    }
}
