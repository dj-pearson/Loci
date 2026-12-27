import SwiftUI
import UIKit

struct LocusContextMenu: ViewModifier {
    let locus: Locus
    let hasHousehold: Bool
    let onViewDetails: () -> Void
    let onEdit: () -> Void
    let onToggleSharing: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                onViewDetails()
            } label: {
                Label(String(localized: "View Details"), systemImage: "eye")
            }

            // Notes other people share are read-only.
            if !locus.isReadOnly {
                Button {
                    onEdit()
                } label: {
                    Label(String(localized: "Edit"), systemImage: "pencil")
                }
            }

            Button {
                UIPasteboard.general.string = locus.transcription
            } label: {
                Label(String(localized: "Copy Transcription"), systemImage: "doc.on.doc")
            }
            .disabled(locus.transcription.isEmpty)

            if locus.isMine && hasHousehold {
                Button {
                    onToggleSharing()
                } label: {
                    Label(
                        locus.isShared
                            ? String(localized: "Unshare with Family")
                            : String(localized: "Share with Family"),
                        systemImage: locus.isShared ? "person.2.slash" : "person.2"
                    )
                }
            }

            if !locus.isReadOnly {
                Divider()

                Button(role: .destructive) {
                    onArchive()
                } label: {
                    Label(String(localized: "Archive"), systemImage: "archivebox")
                }

                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label(String(localized: "Delete"), systemImage: "trash")
                }
            }
        }
    }
}
