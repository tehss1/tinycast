import AppKit
import SQLite3
import Testing

@testable import Tinycast

extension ClipboardSuite {
    @MainActor
    @Suite("Coordinator")
    final class ClipboardCoordinatorTests {
        struct Follow: Sendable, CustomTestStringConvertible {
            let original: String
            let replacement: String
            let query: String
            let filter: ClipboardFilter
            let expectedQuery: String
            let expectedFilter: ClipboardFilter

            var testDescription: String { "\(original) → \(replacement), \"\(query)\" \(filter)" }
        }

        nonisolated static let follows = [
            Follow(
                original: "draft selected", replacement: "final selected", query: "draft", filter: .text,
                expectedQuery: "", expectedFilter: .text),
            Follow(
                original: "draft selected", replacement: "draft revised", query: "draft", filter: .text,
                expectedQuery: "draft", expectedFilter: .text),
            Follow(
                original: "https://old.example", replacement: "https://new.example", query: "old",
                filter: .link, expectedQuery: "", expectedFilter: .link),
            Follow(
                original: "draft selected", replacement: "https://new.example", query: "", filter: .text,
                expectedQuery: "", expectedFilter: .all),
            Follow(
                original: "https://old.example", replacement: "plain final", query: "old", filter: .link,
                expectedQuery: "", expectedFilter: .all),
            Follow(
                original: "https://old.example", replacement: "old final", query: "old", filter: .link,
                expectedQuery: "old", expectedFilter: .all)
        ]

        private let scratch: ScratchDirectory
        private let store: ClipboardStore
        private let palette = PaletteState()
        private let board = NSPasteboard.withUniqueName()
        private var messages: [String] = []

        init() throws {
            scratch = try ScratchDirectory("clipboard-coordinator")
            store = ClipboardStore(directory: scratch.url)
        }

        isolated deinit {
            store.close()
            board.releaseGlobally()
        }

        @Test(arguments: follows, [false, true])
        func theEditedEntryStaysSelectedAndIsCopiedInPlace(_ row: Follow, pinned: Bool) async throws {
            let item = try history(of: row.original, pinned: pinned)
            palette.query = row.query
            palette.clipboardFilter = row.filter
            let follow = palette.followToken

            await edit(item, to: row.replacement)

            let rows = store.search(palette.query, filter: palette.clipboardFilter)
            try #require(rows.indices.contains(palette.selection))
            let selected = rows[palette.selection]
            #expect(selected.id == item.id)
            #expect(selected.text == row.replacement)
            #expect(selected.isPinned == pinned)
            #expect(palette.query == row.expectedQuery)
            #expect(palette.clipboardFilter == row.expectedFilter)
            #expect(palette.restoredSelection == palette.selection)
            #expect(palette.followToken != follow)
            #expect(board.string(forType: .string) == row.replacement)
            #expect(boardIsMarked)
            #expect(store.items.count == 3)
            #expect(messages.isEmpty)
        }

        @Test func aFailedUpdateKeepsHistoryClipboardAndSelection() async throws {
            let item = try history()
            palette.query = "draft"
            palette.clipboardFilter = .text
            palette.selection = 1
            let before = store.items
            let follow = palette.followToken
            let untouched = board.changeCount
            try execute(
                """
                CREATE TRIGGER reject_edit BEFORE UPDATE OF text ON items
                BEGIN SELECT RAISE(ABORT, 'rejected'); END
                """)

            await edit(item)

            #expect(store.items == before)
            #expect(board.changeCount == untouched)
            #expect(messages == ["Couldn’t save the clipboard entry"])
            #expect(palette.query == "draft")
            #expect(palette.clipboardFilter == .text)
            #expect(palette.selection == 1)
            #expect(palette.followToken == follow)

            try execute("DROP TRIGGER reject_edit")
            store.load()
            #expect(store.items.map(\.id) == before.map(\.id))
            #expect(store.items.compactMap(\.text) == before.compactMap(\.text))

            messages = []
            await edit(item)
            #expect(board.string(forType: .string) == "final selected")
            #expect(boardIsMarked)
            #expect(messages.isEmpty)
        }

        @Test func aStoreClosedDuringEditingIsNotDeletion() async throws {
            let item = try history()
            let untouched = board.changeCount

            await edit(item, during: { [store] in store.close() })

            #expect(board.changeCount == untouched)
            #expect(messages.count == 1)
            store.open()
            store.load()
            #expect(store.items.first { $0.id == item.id }?.text == item.text)
        }

        @Test func anEntryDeletedDuringEditingBecomesANewCopy() async throws {
            let item = try history()

            await edit(item, during: { [store] in store.remove(item) })

            #expect(board.string(forType: .string) == "final selected")
            #expect(!boardIsMarked)
            #expect(messages.isEmpty)
            #expect(!store.items.contains { $0.id == item.id })
        }

        @Test func anEditPastTheLimitIsRefused() async throws {
            let item = try history()
            let before = store.items
            let untouched = board.changeCount

            await edit(item, to: String(repeating: "a", count: ClipboardStore.maxTextLength + 1))

            #expect(store.items == before)
            #expect(board.changeCount == untouched)
            #expect(messages.count == 1)
        }

        @Test(arguments: [nil, ""] as [String?])
        func cancelledAndEmptyEditsChangeNothing(_ text: String?) async throws {
            let item = try history()
            let before = store.items
            let untouched = board.changeCount

            await edit(item, to: text)

            #expect(store.items == before)
            #expect(board.changeCount == untouched)
        }

        @Test func aScreenOpenedDuringEditingKeepsItsOwnQueryAndSelection() async throws {
            let item = try history()

            await edit(item) { [palette] in
                palette.prepare(mode: .launcher)
                palette.query = "launcher query"
                palette.selection = 2
            }

            #expect(board.string(forType: .string) == "final selected")
            #expect(boardIsMarked)
            #expect(palette.mode == .launcher)
            #expect(palette.query == "launcher query")
            #expect(palette.selection == 2)
        }

        @Test func deletingAPinnedEntryRequiresConfirmationAndKeepsItOnCancel() async throws {
            let unpinned = try history(of: "ordinary clip", pinned: false)
            let pinnedText = try #require(store.items.first { $0.isPinned })

            let blob = store.imagesDir.appending(path: "pinned-image.png")
            try Data("png".utf8).write(to: blob)
            let seededImage = ClipboardItem(
                id: UUID(), kind: .image, text: nil, imagePath: blob.path, createdAt: .now,
                sourceBundleID: nil, pinnedAt: .now)
            #expect(store.importEntries([seededImage]) == 1)
            let pinnedImage = try #require(store.items.first { $0.id == seededImage.id })

            var prompts: [(title: String, message: String)] = []
            var removedCount = 0

            await ClipboardCoordinator.delete(
                unpinned, from: store,
                confirm: { title, message, _, _ in
                    prompts.append((title, message))
                    return false
                },
                onRemoved: { removedCount += 1 })
            #expect(prompts.isEmpty)
            #expect(removedCount == 1)
            #expect(!store.items.contains { $0.id == unpinned.id })

            await ClipboardCoordinator.delete(
                pinnedText, from: store,
                confirm: { title, message, _, _ in
                    prompts.append((title, message))
                    return false
                },
                onRemoved: { removedCount += 1 })
            #expect(prompts.count == 1)
            #expect(prompts[0].title == "Delete pinned entry?")
            #expect(prompts[0].message.contains("other pin"))
            #expect(removedCount == 1)
            #expect(store.items.contains { $0.id == pinnedText.id })

            await ClipboardCoordinator.delete(
                pinnedImage, from: store,
                confirm: { title, message, _, _ in
                    prompts.append((title, message))
                    return false
                },
                onRemoved: { removedCount += 1 })
            #expect(prompts.count == 2)
            #expect(removedCount == 1)
            #expect(store.items.contains { $0.id == pinnedImage.id })
            #expect(FileManager.default.fileExists(atPath: blob.path))

            await ClipboardCoordinator.delete(
                pinnedImage, from: store,
                confirm: { title, message, _, _ in
                    prompts.append((title, message))
                    return true
                },
                onRemoved: { removedCount += 1 })
            #expect(prompts.count == 3)
            #expect(removedCount == 2)
            #expect(!store.items.contains { $0.id == pinnedImage.id })
            #expect(!FileManager.default.fileExists(atPath: blob.path))
        }

        /// Marked rows are Tinycast's own writes, which capture skips instead of recording a new entry.
        private var boardIsMarked: Bool {
            board.types?.contains(ClipboardManager.internalType) == true
        }

        private func history(of text: String = "draft selected", pinned: Bool = false) throws -> ClipboardItem
        {
            store.addText("other pin", sourceBundleID: nil)
            store.togglePinned(try #require(store.items.first))
            store.addText(text, sourceBundleID: "test.source")
            if pinned { store.togglePinned(try #require(store.items.first)) }
            let item = try #require(store.items.first)
            store.addText("draft another row", sourceBundleID: nil)
            palette.prepare(mode: .clipboard)
            return item
        }

        private func edit(
            _ item: ClipboardItem, to text: String? = "final selected",
            during dialog: @escaping @MainActor () -> Void = {}
        ) async {
            let runner = ClipboardEditRunner(
                store: store, palette: palette, pasteboard: board,
                editText: { _ in
                    dialog()
                    return text
                },
                showMessage: { message, _ in self.messages.append(message) })
            await runner.edit(item)
        }

        private func execute(_ sql: String) throws {
            var db: OpaquePointer?
            let opened = sqlite3_open(store.dbURL.path, &db)
            defer { sqlite3_close(db) }
            try #require(opened == SQLITE_OK)
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
    }
}
