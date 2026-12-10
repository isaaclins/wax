import AppKit
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

extension UTType {
    /// In-app drag payload type for pinned-item transfers. Not registered in
    /// `Info.plist`: only Spotiglass advertises and accepts it, so cross-app
    /// drops never see this type.
    static let spotiglassPinnedItem = UTType(exportedAs: "com.spotiglass.pinned-item")
    /// The same in-app drag when it carries a song: what a playlist row in the sidebar takes to
    /// add the song (#1058). An album, artist or playlist never offers it, so a playlist row
    /// doesn't light up for them and they still pin.
    static let spotiglassSong = UTType(exportedAs: "com.spotiglass.song")
}

/// Drag payload for drag-to-pin: any pin-capable surface (track row, album
/// card, artist header, playlist row) drags one of these onto the sidebar's
/// `dropDestination(for: PinnedItemTransfer.self)`.
struct PinnedItemTransfer: Codable, Equatable, Hashable, Transferable {
    let item: PinnedItem

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .spotiglassPinnedItem)
        // Export only: the sidebar's pin drop keeps reading songs as pins, and a playlist row
        // reads them as ``SongDragTransfer``.
        ProxyRepresentation(exporting: { SongDragTransfer(uri: $0.item.spotifyURI ?? "") })
            .exportingCondition { $0.item.kind == .track && $0.item.spotifyURI != nil }
    }

    /// The items a drag carries on `pasteboard`, one per dragged row, as the drag wrote them. The
    /// sidebar's pin drop reads these: for a song dragged out of a track list, the item providers
    /// SwiftUI hands the drop carry no types at all, so a song never pinned (#1081).
    static func items(on pasteboard: NSPasteboard) -> [PinnedItemTransfer] {
        DragPasteboard.decode(PinnedItemTransfer.self, as: .spotiglassPinnedItem, on: pasteboard)
    }
}

/// A dragged song as a playlist row in the sidebar takes it: drop it there to add it (#1058).
struct SongDragTransfer: Codable, Equatable, Transferable {
    /// The song's playable URI (`spotify:track:…`, `applemusic:song:…`).
    let uri: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .spotiglassSong)
    }

    /// The songs a drag carries on `pasteboard`, one per dragged row, as the drag wrote them.
    static func songs(on pasteboard: NSPasteboard) -> [SongDragTransfer] {
        DragPasteboard.decode(SongDragTransfer.self, as: .spotiglassSong, on: pasteboard)
    }
}

private enum DragPasteboard {
    /// Every item on `pasteboard` that carries `type`, decoded from the JSON the drag's
    /// `CodableRepresentation` wrote.
    static func decode<T: Decodable>(_: T.Type, as type: UTType, on pasteboard: NSPasteboard) -> [T] {
        let pasteboardType = NSPasteboard.PasteboardType(type.identifier)
        return (pasteboard.pasteboardItems ?? []).compactMap { item in
            // try?: an item that isn't one of ours is just not one to take.
            item.data(forType: pasteboardType).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
    }
}
