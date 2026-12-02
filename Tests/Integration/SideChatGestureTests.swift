import XCTest
import UIKit
@testable import AntigravityRemote

@MainActor
final class SideChatGestureTests: XCTestCase {
    func testOnlyInwardPredominantlyHorizontalMotionCanBegin() {
        XCTAssertTrue(SideChatSwipePolicy.shouldBegin(velocity: CGPoint(x: -100, y: 10), translation: .zero))
        XCTAssertFalse(SideChatSwipePolicy.shouldBegin(velocity: CGPoint(x: 100, y: 10), translation: .zero))
        XCTAssertFalse(SideChatSwipePolicy.shouldBegin(velocity: CGPoint(x: -10, y: 100), translation: .zero))
        XCTAssertFalse(SideChatSwipePolicy.shouldBegin(velocity: CGPoint(x: -50, y: 50), translation: .zero))
        XCTAssertTrue(SideChatSwipePolicy.shouldBegin(velocity: .zero, translation: CGPoint(x: -12, y: 1)))
        XCTAssertFalse(SideChatSwipePolicy.shouldBegin(velocity: .zero, translation: .zero))
    }
    func testCompletionRequiresDeliberateDistanceOrInwardFling() {
        XCTAssertTrue(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -90, y: 15), velocity: .zero, width: 375))
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -20, y: 0), velocity: CGPoint(x: -900, y: 0), width: 375))
        XCTAssertTrue(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -32, y: 4), velocity: CGPoint(x: -900, y: 0), width: 375))
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -32, y: 4), velocity: CGPoint(x: 900, y: 0), width: 375))
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -120, y: 4), velocity: CGPoint(x: 900, y: 0), width: 375))
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -90, y: 180), velocity: CGPoint(x: -900, y: 0), width: 375))
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: 90, y: 0), velocity: .zero, width: 375))
        XCTAssertTrue(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -120, y: 5), velocity: .zero, width: 1024))
    }
    func testProgressIsClampedAndInvalidGeometryDoesNotCommit() {
        XCTAssertEqual(SideChatSwipePolicy.progress(translation: CGPoint(x: -100, y: 0), width: 400), 0.25)
        XCTAssertEqual(SideChatSwipePolicy.progress(translation: CGPoint(x: -500, y: 0), width: 400), 1)
        XCTAssertEqual(SideChatSwipePolicy.progress(translation: CGPoint(x: 40, y: 0), width: 400), 0)
        XCTAssertEqual(SideChatSwipePolicy.progress(translation: CGPoint(x: -40, y: 0), width: 0), 0)
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -CGFloat.infinity, y: 0), velocity: .zero, width: 375))
        XCTAssertFalse(SideChatSwipePolicy.shouldComplete(translation: CGPoint(x: -90, y: 0), velocity: .zero, width: .nan))
    }
    func testMarkerAttachesExactlyOneRightEdgeRecognizerAndLeavesExistingGesturesUntouched() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let root = UIViewController(); window.rootViewController = root; window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let existing = UIPanGestureRecognizer(); window.addGestureRecognizer(existing)
        let coordinator = SideChatEdgeCoordinator(enabled: true, onEnded: { _ in })
        let marker = SideChatEdgeMarker(frame: root.view.bounds); marker.isUserInteractionEnabled = false; marker.coordinator = coordinator
        root.view.addSubview(marker)
        coordinator.mount(marker); coordinator.mount(marker)
        let edge = coordinator.recognizer
        XCTAssertEqual(edge?.edges, .right)
        XCTAssertEqual(edge?.maximumNumberOfTouches, 1)
        XCTAssertTrue(edge?.isEnabled == true)
        XCTAssertEqual(window.gestureRecognizers?.filter { $0 === edge }.count, 1)
        XCTAssertTrue(window.gestureRecognizers?.contains(existing) == true)
        coordinator.configure(enabled: false, onProgress: { _ in }, onEnded: { _ in })
        XCTAssertFalse(edge?.isEnabled ?? true)
        marker.removeFromSuperview()
        XCTAssertNil(coordinator.recognizer)
        XCTAssertFalse(window.gestureRecognizers?.contains { $0 === edge } ?? true)
        XCTAssertTrue(window.gestureRecognizers?.contains(existing) == true)
    }
    func testMovingMarkerToAnotherWindowRemovesOldRecognizer() {
        let first = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let second = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        first.rootViewController = UIViewController(); second.rootViewController = UIViewController()
        first.makeKeyAndVisible(); second.makeKeyAndVisible()
        defer { first.isHidden = true; second.isHidden = true }
        let coordinator = SideChatEdgeCoordinator(enabled: true, onEnded: { _ in })
        let marker = SideChatEdgeMarker(frame: first.bounds); marker.coordinator = coordinator
        first.rootViewController!.view.addSubview(marker)
        let old = coordinator.recognizer
        second.rootViewController!.view.addSubview(marker)
        XCTAssertFalse(first.gestureRecognizers?.contains { $0 === old } ?? true)
        XCTAssertTrue(coordinator.recognizer?.view === second)
        coordinator.detach()
        XCTAssertNil(coordinator.recognizer)
    }
}
