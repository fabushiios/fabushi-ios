//
//  VoiceRecordGestureHandler.swift
//  Fabushi
//
//  Production gesture-driven voice recording state machine & interactive controls matching Telegram iOS.
//  Coordinates hold-to-record (>150ms delay), slide-left-to-cancel (<= -100pt),
//  slide-up-to-lock (<= -80pt), live waveform meters, and haptic feedback.
//

import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public enum VoiceRecordingState: Equatable, Sendable {
    case idle
    case holding(duration: TimeInterval, dragOffset: CGSize)
    case locked(duration: TimeInterval, isPaused: Bool)
    case cancelled
}

@MainActor
public final class VoiceRecordGestureHandler: ObservableObject {
    public static let cancelThresholdX: CGFloat = -100.0 // Drag left >= 100pt
    public static let lockThresholdY: CGFloat = -80.0    // Drag up >= 80pt
    public static let holdTriggerDelay: TimeInterval = 0.150 // 150ms
    public static let minimumSendDuration: TimeInterval = 0.5 // 500ms

    @Published public private(set) var state: VoiceRecordingState = .idle
    @Published public private(set) var currentOffset: CGSize = .zero
    @Published public private(set) var liveSamples: [Double] = []
    @Published public var hasMicrophonePermission: Bool = true
    @Published public var showPermissionAlert: Bool = false
    @Published public var showTapHint: Bool = false

    #if canImport(UIKit)
    private var impactLight: UIImpactFeedbackGenerator?
    private var impactMedium: UIImpactFeedbackGenerator?
    private var impactHeavy: UIImpactFeedbackGenerator?
    private var notificationFeedback: UINotificationFeedbackGenerator?
    #endif

    public init() {
        #if canImport(UIKit)
        self.impactLight = UIImpactFeedbackGenerator(style: .light)
        self.impactMedium = UIImpactFeedbackGenerator(style: .medium)
        self.impactHeavy = UIImpactFeedbackGenerator(style: .heavy)
        self.notificationFeedback = UINotificationFeedbackGenerator()
        #endif
    }

    public var isHolding: Bool {
        if case .holding = state { return true }
        return false
    }

    public var isLocked: Bool {
        if case .locked = state { return true }
        return false
    }

    public var isRecording: Bool {
        isHolding || isLocked
    }

    public func onTouchBegan() {
        #if canImport(UIKit)
        impactLight?.prepare()
        impactMedium?.prepare()
        impactHeavy?.prepare()
        #endif
    }

    public func onLongPressTriggered() {
        guard hasMicrophonePermission else {
            showPermissionAlert = true
            return
        }
        #if canImport(UIKit)
        impactLight?.impactOccurred()
        #endif
        state = .holding(duration: 0.0, dragOffset: .zero)
        currentOffset = .zero
        liveSamples.removeAll()
    }

    public func onDragChanged(translation: CGSize) {
        guard case .holding(let dur, _) = state else { return }
        currentOffset = translation

        // Slide-to-cancel check: drag left <= -100pt
        if translation.width <= Self.cancelThresholdX {
            triggerCancel()
            return
        }

        // Slide-to-lock check: drag up <= -80pt
        if translation.height <= Self.lockThresholdY {
            triggerLock(duration: dur)
            return
        }

        state = .holding(duration: dur, dragOffset: translation)
    }

    public func onTouchEnded(duration: TimeInterval, completion: (Bool) -> Void) {
        switch state {
        case .holding(let dur, _):
            let effectiveDuration = max(duration, dur)
            if effectiveDuration >= Self.minimumSendDuration {
                #if canImport(UIKit)
                impactMedium?.impactOccurred()
                #endif
                state = .idle
                currentOffset = .zero
                completion(true) // Should send
            } else {
                state = .idle
                currentOffset = .zero
                // Short tap (<150ms or <0.5s) shows hint
                showTapHint = true
                completion(false) // Too short, discard
            }
        case .locked:
            // Hands-free lock remains active until explicit stop/send/trash
            break
        case .cancelled:
            state = .idle
            currentOffset = .zero
            completion(false)
        case .idle:
            state = .idle
            currentOffset = .zero
            showTapHint = true
            completion(false)
        }
    }

    public func triggerCancel() {
        #if canImport(UIKit)
        impactHeavy?.impactOccurred()
        notificationFeedback?.notificationOccurred(.warning)
        #endif
        state = .cancelled
        currentOffset = .zero
        liveSamples.removeAll()

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if self.state == .cancelled {
                self.state = .idle
            }
        }
    }

    public func triggerLock(duration: TimeInterval) {
        #if canImport(UIKit)
        impactMedium?.impactOccurred()
        #endif
        state = .locked(duration: duration, isPaused: false)
        currentOffset = .zero
    }

    public func togglePause() {
        if case .locked(let dur, let isPaused) = state {
            state = .locked(duration: dur, isPaused: !isPaused)
        }
    }

    public func appendLiveSample(_ sample: Double) {
        let clamped = min(1.0, max(0.0, sample))
        liveSamples.append(clamped)
        if liveSamples.count > 100 {
            liveSamples.removeFirst(liveSamples.count - 100)
        }
    }

    public func updateDuration(_ duration: TimeInterval) {
        switch state {
        case .holding(_, let offset):
            state = .holding(duration: duration, dragOffset: offset)
        case .locked(_, let isPaused):
            state = .locked(duration: duration, isPaused: isPaused)
        default:
            break
        }
    }

    public func reset() {
        state = .idle
        currentOffset = .zero
        liveSamples.removeAll()
        pressTimerTask?.cancel()
        pressTimerTask = nil
    }

    public var pressTimerTask: Task<Void, Never>? = nil
}

// MARK: - v2.6.2 Unified Click-to-Toggle + Press-and-Hold Voice Capture State Machine

public enum FabushiVoiceSTTSource: String, Equatable, Sendable {
    case onDeviceAppleSpeech
    case explicitServerSTT
}

public enum FabushiVoiceSTTState: Equatable, Sendable {
    case idle
    case transcribingOnDevice
    case transcribingServer
    case ready(transcript: String, source: FabushiVoiceSTTSource)
    case permissionDenied(String)
    case unavailable(String)

    public var transcriptText: String? {
        if case .ready(let transcript, _) = self {
            return transcript
        }
        return nil
    }
}

public enum FabushiVoiceCaptureMode: Equatable, Sendable {
    case idle
    case pressing(startedAt: Date, elapsed: TimeInterval, dragOffset: CGSize)
    case clickLocked(elapsed: TimeInterval)
    case holdLocked(elapsed: TimeInterval)
    case reviewReady(durationSeconds: UInt32, waveform5Bit: [UInt8], peakLevel: Double)

    public var isRecording: Bool {
        switch self {
        case .pressing, .clickLocked, .holdLocked:
            return true
        case .idle, .reviewReady:
            return false
        }
    }

    public var isHandsFreeLocked: Bool {
        switch self {
        case .clickLocked, .holdLocked:
            return true
        default:
            return false
        }
    }
}

public enum FabushiVoiceReleaseAction: Equatable, Sendable {
    case lockClickToRecord
    case remainLocked
    case sendRecording
    case discardShortOrSilent
    case cancelled
    case none
}

/// Deterministic single-source state machine supporting BOTH:
/// - **Quick tap (< 350 ms, minimal drag)**: enters hands-free click-to-record (`.clickLocked`)
///   with explicit Send / Cancel / On-Device STT Preview controls.
/// - **Press-and-hold (>= 350 ms)**: slide left (<= -72 pt) to cancel, slide up (<= -56 pt)
///   to lock (`.holdLocked`), or release to send (subject to short/silent audio guard).
@MainActor
@Observable
public final class FabushiUnifiedVoiceCaptureStateMachine {
    public static let quickTapMaxDuration: TimeInterval = 0.35
    public static let quickTapMaxDragDistance: CGFloat = 20.0
    public static let slideCancelThresholdX: CGFloat = -72.0
    public static let slideLockThresholdY: CGFloat = -56.0
    public static let minimumSendDuration: TimeInterval = 0.5
    public static let minimumNonSilentPeakLevel: Double = 0.015

    public private(set) var mode: FabushiVoiceCaptureMode = .idle
    public private(set) var sttState: FabushiVoiceSTTState = .idle
    public private(set) var peakLevel: Double = 0.0
    public private(set) var liveSamples: [Double] = []
    public private(set) var lastDiscardReason: String?

    public init() {}

    public var isRecording: Bool { mode.isRecording }
    public var isHandsFreeLocked: Bool { mode.isHandsFreeLocked }

    /// Begins a unified press gesture from `.idle`. Returns `true` if recording should start.
    @discardableResult
    public func pressDown(at now: Date = Date()) -> Bool {
        guard case .idle = mode else { return false }
        lastDiscardReason = nil
        sttState = .idle
        peakLevel = 0.0
        liveSamples.removeAll()
        mode = .pressing(startedAt: now, elapsed: 0, dragOffset: .zero)
        return true
    }

    /// Direct click-to-record toggle (e.g. VoiceOver or keyboard shortcut).
    /// Returns `true` when entering hands-free recording, `false` when stopping.
    @discardableResult
    public func toggleHandsFreeRecording() -> Bool {
        switch mode {
        case .idle, .reviewReady:
            lastDiscardReason = nil
            sttState = .idle
            peakLevel = 0.0
            liveSamples.removeAll()
            mode = .clickLocked(elapsed: 0)
            return true
        case .pressing, .clickLocked, .holdLocked:
            return false
        }
    }

    public func updateMeter(elapsed: TimeInterval, level: Double) {
        let clamped = min(1.0, max(0.0, level))
        peakLevel = max(peakLevel, clamped)
        liveSamples.append(clamped)
        if liveSamples.count > 100 {
            liveSamples.removeFirst(liveSamples.count - 100)
        }
        switch mode {
        case .pressing(let startedAt, _, let dragOffset):
            mode = .pressing(startedAt: startedAt, elapsed: elapsed, dragOffset: dragOffset)
        case .clickLocked:
            mode = .clickLocked(elapsed: elapsed)
        case .holdLocked:
            mode = .holdLocked(elapsed: elapsed)
        case .idle, .reviewReady:
            break
        }
    }

    /// Processes drag updates while pressing; returns `.cancelled` or `.lockClickToRecord`/`.remainLocked` transition cues.
    @discardableResult
    public func dragChanged(translation: CGSize, at now: Date = Date()) -> FabushiVoiceReleaseAction {
        guard case .pressing(let startedAt, let elapsed, _) = mode else { return .none }
        let currentElapsed = max(elapsed, now.timeIntervalSince(startedAt))
        if translation.width <= Self.slideCancelThresholdX {
            cancel()
            return .cancelled
        }
        if translation.height <= Self.slideLockThresholdY {
            mode = .holdLocked(elapsed: currentElapsed)
            return .remainLocked
        }
        mode = .pressing(startedAt: startedAt, elapsed: currentElapsed, dragOffset: translation)
        return .none
    }

    /// Evaluates finger release: distinguishes quick tap (hands-free click-to-record lock)
    /// from press-and-hold release (send vs short/silent guard).
    public func pressUp(
        at now: Date = Date(),
        recordedDuration: TimeInterval? = nil,
        translation: CGSize = .zero
    ) -> FabushiVoiceReleaseAction {
        switch mode {
        case .pressing(let startedAt, let elapsed, let lastDrag):
            let effectiveDrag = (translation == .zero) ? lastDrag : translation
            let dragMagnitude = hypot(effectiveDrag.width, effectiveDrag.height)
            let pressDuration = max(0, now.timeIntervalSince(startedAt))
            let effectiveDuration = max(recordedDuration ?? 0, max(elapsed, pressDuration))

            if pressDuration < Self.quickTapMaxDuration && dragMagnitude < Self.quickTapMaxDragDistance {
                mode = .clickLocked(elapsed: effectiveDuration)
                return .lockClickToRecord
            }

            if isShortOrSilent(duration: effectiveDuration, peak: peakLevel, hasSamples: !liveSamples.isEmpty) {
                lastDiscardReason = "short_or_silent"
                reset()
                return .discardShortOrSilent
            }

            mode = .idle
            return .sendRecording

        case .clickLocked, .holdLocked:
            return .remainLocked

        case .idle, .reviewReady:
            return .none
        }
    }

    /// Validates duration and RMS peak before sending from a hands-free locked recording.
    public func finishLockedRecording(recordedDuration: TimeInterval) -> FabushiVoiceReleaseAction {
        guard mode.isHandsFreeLocked else { return .none }
        if isShortOrSilent(duration: recordedDuration, peak: peakLevel, hasSamples: !liveSamples.isEmpty) {
            lastDiscardReason = "short_or_silent"
            reset()
            return .discardShortOrSilent
        }
        mode = .idle
        return .sendRecording
    }

    /// Transitions a locked recording into pre-send review with 5-bit packed waveform so
    /// the user can inspect or trigger on-device / explicit opt-in server STT preview.
    public func enterReview(durationSeconds: UInt32, samples: [Double]) {
        let effectiveSamples = samples.isEmpty ? liveSamples : samples
        let packed = WaveformCodec5Bit.encode(samples: effectiveSamples)
        mode = .reviewReady(durationSeconds: durationSeconds, waveform5Bit: packed, peakLevel: peakLevel)
    }

    public func setSTTState(_ next: FabushiVoiceSTTState) {
        sttState = next
    }

    public func cancel() {
        reset()
    }

    public func reset() {
        mode = .idle
        sttState = .idle
        peakLevel = 0.0
        liveSamples.removeAll()
    }

    public func isShortOrSilent(duration: TimeInterval, peak: Double, hasSamples: Bool) -> Bool {
        if duration < Self.minimumSendDuration {
            return true
        }
        if hasSamples && peak < Self.minimumNonSilentPeakLevel {
            return true
        }
        return false
    }
}

// MARK: - Voice Record Gesture Button View
public struct VoiceRecordGestureButton: View {
    @ObservedObject public var handler: VoiceRecordGestureHandler
    public let onSendVoice: () -> Void
    public let onCancelVoice: () -> Void

    public init(
        handler: VoiceRecordGestureHandler,
        onSendVoice: @escaping () -> Void,
        onCancelVoice: @escaping () -> Void
    ) {
        self.handler = handler
        self.onSendVoice = onSendVoice
        self.onCancelVoice = onCancelVoice
    }

    public var body: some View {
        ZStack {
            // Main Microphone Icon Button
            Image(systemName: handler.isRecording ? "mic.fill" : "mic.fill")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(handler.isRecording ? Color.red : Color.secondary)
                .scaleEffect(handler.isRecording ? 1.25 : 1.0)
                .offset(handler.isHolding ? handler.currentOffset : .zero)
                .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.8), value: handler.currentOffset)
        }
        .frame(width: 36, height: 36)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !handler.isRecording {
                        if handler.pressTimerTask == nil {
                            handler.onTouchBegan()
                            handler.pressTimerTask = Task { @MainActor in
                                try? await Task.sleep(nanoseconds: UInt64(VoiceRecordGestureHandler.holdTriggerDelay * 1_000_000_000))
                                if !Task.isCancelled {
                                    handler.onLongPressTriggered()
                                }
                            }
                        }
                    } else if handler.isHolding {
                        handler.onDragChanged(translation: value.translation)
                    }
                }
                .onEnded { value in
                    handler.pressTimerTask?.cancel()
                    handler.pressTimerTask = nil
                    let duration: TimeInterval
                    if case .holding(let dur, _) = handler.state {
                        duration = dur
                    } else {
                        duration = 0.0
                    }
                    handler.onTouchEnded(duration: duration) { shouldSend in
                        if shouldSend {
                            onSendVoice()
                        } else {
                            onCancelVoice()
                        }
                    }
                }
        )
    }
}
