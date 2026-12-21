import Foundation
import QuartzCore

/// Stores software event timestamps from the monotonic media clock.
public actor TimingEngine {
    public private(set) var onset: CFTimeInterval?
    public private(set) var response: CFTimeInterval?
    public private(set) var refreshRateHz: Int

    public init(refreshRateHz: Int = 60) {
        self.refreshRateHz = refreshRateHz >= 120 ? 120 : 60
    }

    public nonisolated static func now() -> CFTimeInterval { CACurrentMediaTime() }

    @discardableResult
    public func captureOnset(at timestamp: CFTimeInterval = TimingEngine.now()) -> CFTimeInterval {
        onset = timestamp
        response = nil
        return timestamp
    }

    @discardableResult
    public func captureResponse(at timestamp: CFTimeInterval = TimingEngine.now()) -> CFTimeInterval {
        response = timestamp
        return timestamp
    }

    public func recordTrial(index: Int, onset: CFTimeInterval?, response: CFTimeInterval?,
                            status: TrialStatus, correct: Bool? = nil) -> Trial {
        self.onset = onset
        self.response = response
        return Trial(index: index, onset: onset, response: response, status: status, correct: correct)
    }

    public func setRefreshRate(_ rate: Int) {
        refreshRateHz = rate >= 120 ? 120 : 60
    }
}

#if os(iOS)
import UIKit

public enum RefreshMode: String, CaseIterable, Identifiable, Sendable {
    case sixtyHz = "60 Hz Cap"
    case proMotion = "120 Hz ProMotion"

    public var id: Self { self }
    public var targetHz: Int { self == .proMotion ? 120 : 60 }

    public static func adaptive(for screen: UIScreen) -> Self {
        screen.maximumFramesPerSecond >= 120 ? .proMotion : .sixtyHz
    }

    public var range: CAFrameRateRange {
        switch self {
        case .sixtyHz: return CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        case .proMotion: return CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        }
    }
}

/// Runs a native display link on the main run loop.
@MainActor
public final class DisplayClock: NSObject {
    public let mode: RefreshMode
    private var link: CADisplayLink?
    private let tick: (CFTimeInterval, CFTimeInterval, CFTimeInterval) -> Void

    public init(mode: RefreshMode, tick: @escaping (CFTimeInterval, CFTimeInterval, CFTimeInterval) -> Void) {
        self.mode = mode
        self.tick = tick
    }

    public func start() {
        guard link == nil else { return }
        let displayLink = CADisplayLink(target: self, selector: #selector(update(_:)))
        displayLink.preferredFrameRateRange = mode.range
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    public func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func update(_ displayLink: CADisplayLink) {
        tick(displayLink.timestamp, displayLink.targetTimestamp, CACurrentMediaTime())
    }
}
#endif
