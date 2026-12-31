import AppKit
import SwiftUI
import XCTest
@testable import TinyJellyfin

@MainActor
final class CarStatusViewTests: XCTestCase {
    private func height(_ view: CarStatusView, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: view.frame(width: width)).fittingSize.height
    }

    /// Looking, syncing, waiting, up to date, full and failed all take the same room, so the
    /// Downloads page does not move as the car's status changes.
    func testEveryStatusIsTheSameHeight() {
        let states: [(String, CarStatusView)] = [
            ("looking", CarStatusView(headline: "Looking for the car…", detail: CarStatusView.waitingDetail, busy: true)),
            ("syncing", CarStatusView(headline: "Syncing with the car…", detail: "12 GB free in the car", busy: true)),
            ("syncing, space unknown", CarStatusView(headline: "Syncing with the car…", detail: nil, busy: true)),
            ("waiting", CarStatusView(headline: "Waiting for the car", detail: CarStatusView.waitingDetail)),
            ("up to date", CarStatusView(headline: "Car is up to date", detail: "12 GB free in the car")),
            ("sending", CarStatusView(headline: "Sending 2 titles to the car", detail: "12 GB free in the car")),
            ("sending, with its bar", CarStatusView(headline: "Sending 2 titles to the car", detail: "12 GB free in the car", progress: 0.36)),
            ("syncing while sending", CarStatusView(headline: "Syncing with the car…", detail: "12 GB free in the car", busy: true, progress: 0.36)),
            ("full", CarStatusView(headline: "Car box is full", detail: "0 KB free in the car")),
            ("failed", CarStatusView(headline: "Couldn't sync with the car", retry: {})),
        ]
        for width in [280, 340, 400] as [CGFloat] {
            let heights = states.map { height($0.1, width: width) }
            let first = heights[0]
            XCTAssertGreaterThan(first, 40, "a headline and a detail at \(width)")
            for (state, tall) in zip(states, heights) {
                XCTAssertEqual(tall, first, accuracy: 0.5, "\(state.0) at \(width): \(heights)")
            }
        }
    }
}
