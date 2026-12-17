import SwiftUI
import UIKit
import XCTest
@testable import NekoWidget

/// What VoiceOver reads and offers (11/14 review: 読み上げと大きい文字):
/// turning a book's pages and a まど tile. Synthetic values only.
final class AccessibilitySpeechTests: XCTestCase {
    func testBookPageNumberReadsThePageAndTurnsWithinTheBook() {
        typealias Access = BookPageAccess
        XCTAssertEqual(Access.label, "ページをめくる")
        XCTAssertEqual(Access.value(index: 2, count: 8), "8ページ中3ページ目")
        XCTAssertEqual(Access.turned(2, count: 8, forward: true), 3)
        XCTAssertEqual(Access.turned(2, count: 8, forward: false), 1)
        // Never past either end.
        XCTAssertEqual(Access.turned(7, count: 8, forward: true), 7)
        XCTAssertEqual(Access.turned(0, count: 8, forward: false), 0)
        XCTAssertEqual(Access.turned(0, count: 0, forward: true), 0)
        XCTAssertEqual([Access.next, Access.previous], ["次のページ", "前のページ"])
    }

    @MainActor
    func testCompletedCurlReopensAtTheSamePrintAfterTheReaderWasTemporarilyRemoved() throws {
        let leaves = (0..<5).map { MonthlyBookView.Leaf.photo(PhotoPresentation(localIdentifier: String($0)), nil) }
        let reading = BookReadingPosition()
        let selection = reading.selection(for: "Y2026", in: leaves)
        selection.wrappedValue = 2
        let pages = leaves.indices.map { Text(verbatim: String($0)) }
        let book = PageCurlView(pages: pages, index: selection)
        let coordinator = book.makeCoordinator()
        let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.update(book, on: pager)
        let previous = try XCTUnwrap(coordinator.page(at: 2))
        let next = try XCTUnwrap(coordinator.page(at: 3))
        coordinator.pageViewController(pager, willTransitionTo: [next])
        pager.setViewControllers([next], direction: .forward, animated: false)
        coordinator.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [previous],
                                       transitionCompleted: true)
        XCTAssertEqual(selection.wrappedValue, 3)
        XCTAssertEqual(reading.selection(for: "Y2026", in: [MonthlyBookView.Leaf]()).wrappedValue, 0)

        let restored = PageCurlView(pages: pages, index: reading.selection(for: "Y2026", in: leaves))
        let newCoordinator = restored.makeCoordinator()
        let newPager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        newCoordinator.update(restored, on: newPager)
        XCTAssertTrue(newPager.viewControllers?.first === newCoordinator.page(at: 3))
    }

    @MainActor
    func testBookRefreshDoesNotUndoTheVisibleTurnBeforeTheBindingCatchesUp() throws {
        var index = 2
        let book = PageCurlView(pages: (0..<4).map { Text(verbatim: "\($0)") },
                                index: Binding(get: { index }, set: { index = $0 }))
        let coordinator = book.makeCoordinator()
        let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.update(book, on: pager)
        let old = try XCTUnwrap(coordinator.page(at: 2))
        let next = try XCTUnwrap(coordinator.page(at: 3))
        coordinator.pageViewController(pager, willTransitionTo: [next])
        pager.setViewControllers([next], direction: .forward, animated: false)
        coordinator.update(book, on: pager)
        XCTAssertTrue(pager.viewControllers?.first === next)
        XCTAssertEqual(index, 2)
        coordinator.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [old],
                                       transitionCompleted: true)
        XCTAssertEqual(index, 3)
        XCTAssertTrue(pager.viewControllers?.first === next)
    }

    @MainActor
    func testRemovingPagesBeforeSwiftUIClampsTheIndexCannotLeaveAnOldPhotoVisible() throws {
        var index = 3
        let binding = Binding(get: { index }, set: { index = $0 })
        let book = PageCurlView(pages: (0..<5).map { Text(verbatim: "\($0)") }, index: binding)
        let coordinator = book.makeCoordinator()
        let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.update(book, on: pager)
        let removed = try XCTUnwrap(coordinator.page(at: index))
        XCTAssertTrue(pager.viewControllers?.first === removed)

        // The updated permission scope has reached UIKit first. The old
        // controller must not remain on screen for the next render pass.
        let reduced = PageCurlView(pages: Array(book.pages.prefix(2)), index: binding)
        coordinator.update(reduced, on: pager)
        let last = try XCTUnwrap(coordinator.page(at: 1))
        XCTAssertTrue(pager.viewControllers?.first === last)
        XCTAssertNil(coordinator.position(of: removed))
        index = 1
        coordinator.update(reduced, on: pager)
        XCTAssertTrue(pager.viewControllers?.first === last)
    }

    @MainActor
    func testBookWaitsForBothTurnsAndUsesTheLatestLeafCount() throws {
        var index = 0
        let binding = Binding(get: { index }, set: { index = $0 })
        let book = PageCurlView(pages: (0..<4).map { Text(verbatim: "\($0)") }, index: binding)
        let coordinator = book.makeCoordinator()
        let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.update(book, on: pager)
        let cover = try XCTUnwrap(coordinator.page(at: 0))
        let first = try XCTUnwrap(coordinator.page(at: 1))
        let second = try XCTUnwrap(coordinator.page(at: 2))
        coordinator.pageViewController(pager, willTransitionTo: [first])
        coordinator.pageViewController(pager, willTransitionTo: [second])
        pager.setViewControllers([second], direction: .forward, animated: false)
        coordinator.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [cover],
                                       transitionCompleted: true)
        coordinator.update(PageCurlView(pages: Array(book.pages.prefix(3)), index: binding), on: pager)
        coordinator.update(PageCurlView(pages: Array(book.pages.prefix(2)), index: binding), on: pager)
        XCTAssertTrue(coordinator.page(at: 2) === second)
        XCTAssertTrue(pager.viewControllers?.first === second)
        XCTAssertEqual(index, 0)
        coordinator.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [first],
                                       transitionCompleted: true)
        XCTAssertEqual(index, 1)
        XCTAssertNil(coordinator.page(at: 2))
        XCTAssertTrue(pager.viewControllers?.first === coordinator.page(at: 1))
    }

    @MainActor
    func testCancelledTurnRefreshesTheBookAndStillAcceptsPageNumberActions() throws {
        var index = 1
        let binding = Binding(get: { index }, set: { index = $0 })
        let book = PageCurlView(pages: (0..<3).map { Text(verbatim: "\($0)") }, index: binding)
        let coordinator = book.makeCoordinator()
        let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.update(book, on: pager)
        let original = try XCTUnwrap(coordinator.page(at: 1))
        let cover = try XCTUnwrap(coordinator.page(at: 0))
        coordinator.pageViewController(pager, willTransitionTo: [cover])
        let refreshed = PageCurlView(pages: Array(book.pages.prefix(2)), index: binding)
        coordinator.update(refreshed, on: pager)
        coordinator.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [original],
                                       transitionCompleted: false)
        XCTAssertEqual(index, 1)
        XCTAssertNil(coordinator.page(at: 2))
        XCTAssertTrue(pager.viewControllers?.first === coordinator.page(at: 1))
        index = BookPageAccess.turned(index, count: 2, forward: false)
        coordinator.update(refreshed, on: pager)
        XCTAssertTrue(pager.viewControllers?.first === coordinator.page(at: 0))
    }

    func testWindowTileSaysWhoSentItAndWhen() {
        typealias Speech = GroupPhotoTileSpeech
        XCTAssertEqual(Speech.photo(sender: "ママ", isOwn: false, day: "3日前", reported: false, hidden: false),
                       "ママからの写真、3日前")
        XCTAssertEqual(Speech.photo(sender: "ゆい", isOwn: true, day: "今日", reported: false, hidden: false),
                       "自分が届けた写真、今日")
        XCTAssertEqual(Speech.photo(sender: " ", isOwn: false, day: "10月19日", reported: true, hidden: true),
                       "名前のない人からの写真、10月19日、通報した写真")
        XCTAssertEqual(Speech.photo(sender: "パパ", isOwn: false, day: "昨日", reported: false, hidden: true),
                       "パパからの写真、昨日、表示していない写真")
    }

    func testWindowTileHeartSaysWhetherThisPersonSentOne() {
        typealias Speech = GroupPhotoTileSpeech
        XCTAssertEqual(Speech.heart(mine: false, canHeart: true), "ハートを送る")
        XCTAssertEqual(Speech.heart(mine: true, canHeart: true), "ハートを送りました")
        // Own photo, or a former member: the count alone, no offer.
        XCTAssertEqual(Speech.heart(mine: false, canHeart: false), "ハート")
        XCTAssertEqual(Speech.heart(mine: true, canHeart: false), "ハートを送りました")
    }

    func testWindowPhotoHeartGiversAreNamedUpToThreeThenCircles() {
        typealias Givers = GroupHeartGivers
        XCTAssertEqual(Givers.names(["お母さん"]), "お母さん")
        XCTAssertEqual(Givers.names(["お母さん", "おばあちゃん"]), "お母さん・おばあちゃん")
        XCTAssertEqual(Givers.names(["あなた", nil, "パパ"]), "あなた・以前のメンバー・パパ")
        XCTAssertNil(Givers.names([]))
        XCTAssertNil(Givers.names(["a", "b", "c", "d"]))
        XCTAssertNil(Givers.othersLabel(count: 3))
        XCTAssertEqual(Givers.othersLabel(count: 4), "ほか1人")
        XCTAssertEqual(Givers.othersLabel(count: 5), "ほか2人")
        XCTAssertEqual(GroupPhotoTileSpeech.givers(["お母さん", "おばあちゃん"]),
                       "ハートを送った人：お母さん、おばあちゃん")
    }
}
