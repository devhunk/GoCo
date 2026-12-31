import SwiftUI

/// Cards that scale up on hover, scale down on press, with a soft shadow.
/// On iOS a quick tap also plays the press dip before the card opens.
struct InteractiveCardStyle: PrimitiveButtonStyle {
    var showShadow = true
    var hoverScale: CGFloat = 1.02
    var pressScale: CGFloat = 0.98

    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        Button(role: configuration.role, action: configuration.trigger) { configuration.label }
            .buttonStyle(MacInteractiveCardStyle(showShadow: showShadow, hoverScale: hoverScale,
                                                 pressScale: pressScale))
        #else
        PulsePressButton(configuration: configuration, actionDelay: PulsePress.openDelay,
                         feedback: ScalePressFeedback(scale: pressScale - 0.02))
        #endif
    }
}

#if os(macOS)
private struct MacInteractiveCardStyle: ButtonStyle {
    var showShadow: Bool
    var hoverScale: CGFloat
    var pressScale: CGFloat
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? pressScale : (isHovering ? hoverScale : 1.0)))
            .shadow(
                color: showShadow && isHovering ? .black.opacity(0.15) : .clear,
                radius: isHovering ? 12 : 0,
                x: 0,
                y: isHovering ? 4 : 0
            )
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.spring, value: configuration.isPressed)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.spring, value: isHovering)
            .scrollAwareHover { isHovering = $0 }
    }
}
#endif

// MARK: - Tap pulse

enum PulsePress {
    /// How long a quick tap shows the dip before the action runs.
    static let pulseDuration: Duration = .milliseconds(110)
    /// Opening actions wait this long so the dip is seen before the push.
    /// macOS shows presses through hover and mouse-down, so it opens at once.
    #if os(iOS)
    static let openDelay: Duration = .milliseconds(90)
    #else
    static let openDelay: Duration = .zero
    #endif
}

/// How a control looks for a given pressed state.
protocol PressFeedback {
    associatedtype Body: View
    @ViewBuilder func body(label: ButtonStyleConfiguration.Label, isPressed: Bool) -> Body
}

struct ScalePressFeedback: PressFeedback {
    var scale: CGFloat = 0.96
    var dimming: Double = 0.85
    var anchor: UnitPoint = .center

    func body(label: ButtonStyleConfiguration.Label, isPressed: Bool) -> some View {
        label.modifier(TouchPressEffect(isPressed: isPressed, scale: scale, dimming: dimming, anchor: anchor))
    }
}

struct RowHighlightPressFeedback: PressFeedback {
    var cornerRadius: CGFloat = Theme.Radius.standard

    func body(label: ButtonStyleConfiguration.Label, isPressed: Bool) -> some View {
        label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.primary.opacity(isPressed ? 0.08 : 0))
            )
            .animation(isPressed ? .easeOut(duration: 0.08) : .easeOut(duration: 0.35), value: isPressed)
    }
}

/// Inside a scroll view a quick tap never publishes `isPressed` (the scroll
/// view delays touches, then begins and ends them in one update), so the tap
/// itself plays a short pulse. Held presses still track the finger.
struct PulsePressButton<Feedback: PressFeedback>: View {
    let configuration: PrimitiveButtonStyleConfiguration
    var actionDelay: Duration = .zero
    let feedback: Feedback

    @State private var pulsing = false
    @State private var pulseTask: Task<Void, Never>?
    @State private var actionPending = false
    @State private var sawPressed = false
    @State private var clearPressedTask: Task<Void, Never>?

    var body: some View {
        Button(role: configuration.role, action: tap) { configuration.label }
            .buttonStyle(PulsePressReader(feedback: feedback, pulsing: pulsing,
                                          onPressedChange: handlePressedChange))
            .onDisappear {
                pulseTask?.cancel()
                pulseTask = nil
                clearPressedTask?.cancel()
                clearPressedTask = nil
                pulsing = false
                actionPending = false
                sawPressed = false
            }
    }

    private func handlePressedChange(_ pressed: Bool) {
        clearPressedTask?.cancel()
        clearPressedTask = nil
        if pressed {
            sawPressed = true
        } else if sawPressed {
            clearPressedTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(50)) }
                catch { return }
                guard !Task.isCancelled else { return }
                sawPressed = false
            }
        }
    }

    private func tap() {
        // A second tap during the short open delay must not open twice.
        guard !actionPending else { return }
        clearPressedTask?.cancel()
        clearPressedTask = nil
        let alreadyPressed = sawPressed
        sawPressed = false
        pulseTask?.cancel()
        pulseTask = nil
        let trigger = configuration.trigger
        // A held press already showed its feedback, so fire immediately without
        // lingering in the pressed state or waiting out the synthetic open delay.
        if alreadyPressed {
            pulsing = false
            trigger()
            return
        }
        pulsing = true
        if actionDelay > .zero {
            actionPending = true
        } else {
            trigger()
        }
        let delay = actionDelay
        pulseTask = Task { @MainActor in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                actionPending = false
                if !Task.isCancelled { trigger() }
            }
            let remaining = PulsePress.pulseDuration - delay
            if remaining > .zero {
                do { try await Task.sleep(for: remaining) } catch { return }
            }
            pulsing = false
        }
    }
}

private struct PulsePressReader<Feedback: PressFeedback>: ButtonStyle {
    let feedback: Feedback
    let pulsing: Bool
    let onPressedChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        feedback.body(label: configuration.label, isPressed: configuration.isPressed || pulsing)
            .onChange(of: configuration.isPressed, perform: onPressedChange)
    }
}

/// Touch-down feedback shared by cards and covers: a quick dip on press and a
/// springy release. Reduce Motion keeps only the dimming.
struct TouchPressEffect: ViewModifier {
    let isPressed: Bool
    var scale: CGFloat = 0.96
    var dimming: Double = 0.85
    var anchor: UnitPoint = .center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedPressed: Bool

    init(isPressed: Bool, scale: CGFloat = 0.96, dimming: Double = 0.85, anchor: UnitPoint = .center) {
        self.isPressed = isPressed
        self.scale = scale
        self.dimming = dimming
        self.anchor = anchor
        _animatedPressed = State(initialValue: isPressed)
    }

    func body(content: Content) -> some View {
        content
            .scaleEffect(animatedPressed && !reduceMotion ? scale : 1, anchor: anchor)
            .opacity(animatedPressed ? dimming : 1)
            // Drive only scale/opacity in their own transaction so synchronous
            // label state changes from trigger() never inherit the press easing.
            .onChange(of: isPressed) { pressed in
                let animation: Animation = pressed
                    ? (reduceMotion ? AppAnimation.quick : .easeOut(duration: 0.12))
                    : (reduceMotion ? AppAnimation.quick : AppAnimation.spring)
                withAnimation(animation) {
                    animatedPressed = pressed
                }
            }
            .onDisappear { animatedPressed = false }
    }
}

/// Press-only card feedback (no hover lift), for cards that were `.plain`.
struct CardPressStyle: PrimitiveButtonStyle {
    var pressScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PulsePressButton(configuration: configuration, actionDelay: PulsePress.openDelay,
                         feedback: ScalePressFeedback(scale: pressScale))
    }
}

/// Section titles ("xx >"): dim and settle slightly toward the leading edge.
struct HeaderPressStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PulsePressButton(configuration: configuration, actionDelay: PulsePress.openDelay,
                         feedback: ScalePressFeedback(scale: 0.97, dimming: 0.5, anchor: .leading))
    }
}

/// Full-width rows: a rounded highlight behind the row while pressed.
struct RowPressStyle: PrimitiveButtonStyle {
    var cornerRadius: CGFloat = Theme.Radius.standard

    func makeBody(configuration: Configuration) -> some View {
        PulsePressButton(configuration: configuration, actionDelay: PulsePress.openDelay,
                         feedback: RowHighlightPressFeedback(cornerRadius: cornerRadius))
    }
}

/// List rows with a hover background highlight.
struct InteractiveRowStyle: ButtonStyle {
    var cornerRadius: CGFloat = Theme.Radius.standard
    var hoverColor: Color = .primary.opacity(0.06)

    #if os(macOS)
    @State private var isHovering = false
    #endif

    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovering || configuration.isPressed ? hoverColor : .clear)
            )
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .animation(AppAnimation.quick, value: configuration.isPressed)
            .animation(AppAnimation.quick, value: isHovering)
            .scrollAwareHover { isHovering = $0 }
        #else
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(configuration.isPressed ? hoverColor : .clear)
            )
            .opacity(configuration.isPressed ? 0.8 : 1.0)
            .animation(AppAnimation.quick, value: configuration.isPressed)
        #endif
    }
}

/// Subtle press feedback for icon buttons; quick taps pulse too.
struct PressableButtonStyle: PrimitiveButtonStyle {
    var pressScale: CGFloat = 0.9

    func makeBody(configuration: Configuration) -> some View {
        PulsePressButton(configuration: configuration,
                         feedback: ScalePressFeedback(scale: pressScale, dimming: 0.7))
    }
}

/// Filter chips (category pickers).
struct ChipButtonStyle: ButtonStyle {
    var isSelected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(macOS)
    @State private var isHovering = false
    #endif

    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        configuration.label
            .font(Theme.Typography.secondary.weight(isSelected ? .semibold : .medium))
            .padding(.horizontal, Theme.Spacing.control)
            .padding(.vertical, Theme.Spacing.small)
            .background(
                Capsule().fill(
                    isSelected
                        ? AnyShapeStyle(Theme.accent)
                        : AnyShapeStyle(.primary.opacity(isHovering ? 0.1 : 0.06))
                )
            )
            .foregroundStyle(isSelected ? .white : .primary)
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.95 : (isHovering ? 1.03 : 1.0)))
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.spring, value: configuration.isPressed)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.spring, value: isHovering)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.snappy, value: isSelected)
            .scrollAwareHover { isHovering = $0 }
        #else
        configuration.label
            .font(Theme.Typography.secondary.weight(isSelected ? .semibold : .medium))
            .padding(.horizontal, Theme.Spacing.control)
            .padding(.vertical, Theme.Spacing.small)
            .background(
                Capsule().fill(
                    isSelected
                        ? AnyShapeStyle(Theme.accent)
                        : AnyShapeStyle(.primary.opacity(0.06))
                )
            )
            .foregroundStyle(isSelected ? .white : .primary)
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.95 : 1.0))
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.spring, value: configuration.isPressed)
            .animation(reduceMotion ? AppAnimation.quick : AppAnimation.snappy, value: isSelected)
        #endif
    }
}

extension PrimitiveButtonStyle where Self == InteractiveCardStyle {
    static var interactiveCard: InteractiveCardStyle { InteractiveCardStyle() }
}

extension ButtonStyle where Self == InteractiveRowStyle {
}

extension PrimitiveButtonStyle where Self == CardPressStyle {
    static var cardPress: CardPressStyle { CardPressStyle() }
}

extension PrimitiveButtonStyle where Self == HeaderPressStyle {
    static var headerPress: HeaderPressStyle { HeaderPressStyle() }
}

extension PrimitiveButtonStyle where Self == RowPressStyle {
    static var rowPress: RowPressStyle { RowPressStyle() }
}

extension PrimitiveButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}

extension ButtonStyle where Self == ChipButtonStyle {
    static func chip(isSelected: Bool) -> ChipButtonStyle { ChipButtonStyle(isSelected: isSelected) }
}


/// Shared symbol changes, with the same meaning on the iPadOS 16 fallback.
struct PlayerSymbolTransition: ViewModifier {
    let symbol: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceMotion {
            content
                .contentTransition(.opacity)
                .animation(AppAnimation.quick, value: symbol)
        } else if #available(iOS 17.0, macOS 14.0, watchOS 10.0, *) {
            content
                .contentTransition(.symbolEffect(.replace, options: .speed(1.6)))
                .animation(.easeInOut(duration: 0.22), value: symbol)
        } else {
            content
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.18), value: symbol)
        }
    }
}

extension View {
    /// Cross-fades SF Symbols on watchOS and iOS with a Reduce Motion fallback.
    func symbolTransition(_ symbol: String) -> some View {
        modifier(PlayerSymbolTransition(symbol: symbol))
    }
}

/// Only explicit user feedback advances this trigger; mounting a row never bounces.
struct PlayerSymbolBounce: ViewModifier {
    let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fallbackScale: CGFloat = 1
    @State private var fallbackTask: Task<Void, Never>?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            content
                .symbolEffect(.bounce, options: .speed(1.3), value: trigger)
                .symbolEffectsRemoved(reduceMotion)
        } else {
            content
                .scaleEffect(reduceMotion ? 1 : fallbackScale)
                .onChange(of: trigger) { _ in
                    fallbackTask?.cancel()
                    guard !reduceMotion else { fallbackScale = 1; return }
                    fallbackTask = Task { @MainActor in
                        withAnimation(.easeOut(duration: 0.1)) { fallbackScale = 1.12 }
                        do { try await Task.sleep(for: .milliseconds(100)) }
                        catch { return }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.6)) { fallbackScale = 1 }
                    }
                }
                .onDisappear {
                    fallbackTask?.cancel()
                    fallbackTask = nil
                    fallbackScale = 1
                }
        }
    }
}

/// Feedback lives inside the existing hit area, so controls do not move or resize.
struct PlayerTransportButtonStyle: ButtonStyle {
    var diameter: CGFloat = 44
    var tint: Color = .primary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.9 : 1)
            .background {
                Circle()
                    .fill(tint.opacity(configuration.isPressed ? 0.1 : 0))
                    .frame(width: diameter, height: diameter)
                    .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: configuration.isPressed ? 0.1 : 0.24),
                       value: configuration.isPressed)
    }
}
