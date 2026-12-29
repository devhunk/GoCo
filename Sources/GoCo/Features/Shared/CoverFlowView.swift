#if os(iOS)
import QuartzCore
#endif
import SwiftUI

/// Where each cover stands, in multiples of the cover's side.
///
/// After the classic Cover Flow: the centered cover faces the viewer, the rest
/// turn towards it and overlap. Interpolating one slot in between keeps every
/// position continuous while the row is dragged.
struct CoverFlowGeometry: Equatable {
    static let reflectionRatio: CGFloat = 0.42
    private static let sideAngle: Double = 66
    private static let sideScale: CGFloat = 0.9
    private static let firstGap: CGFloat = 0.62
    private static let step: CGFloat = 0.25
    private static let perspective: CGFloat = 0.24

    let side: CGFloat
    let center: CGPoint
    /// Covers that can be seen on each side of the centered one.
    let reach: Int

    init(size: CGSize) {
        side = max(60, min(size.height * 0.66, size.width * 0.46))
        // The covers and their captions are balanced as one block.
        center = CGPoint(x: size.width / 2, y: max(side / 2 + 8, size.height * 0.46))
        let slots = (size.width / 2 / side - Self.firstGap) / Self.step
        reach = max(2, Int(slots.rounded(.up)) + 2)
    }

    func x(_ distance: CGFloat) -> CGFloat {
        let near = min(1, max(-1, distance))
        return (near * Self.firstGap + (distance - near) * Self.step) * side
    }

    /// The finger's travel that moves the row by one cover.
    var dragStep: CGFloat { side * 0.42 }

    func dimming(_ distance: CGFloat) -> Double {
        let distance = abs(distance)
        return Double(min(0.6, min(1, distance) * 0.16 + max(0, distance - 1) * 0.05))
    }

    /// How far a flip pushes the neighbours of the centered cover aside.
    func spread(_ distance: CGFloat, flip: CGFloat) -> CGFloat {
        min(1, max(-1, distance)) * abs(flip) * side * 0.7
    }

    /// The turn about the cover's own center; the reflection below it follows.
    /// `flip` turns the centered cover further: ±1 is edge-on, ±2 its back.
    func pose(_ distance: CGFloat, flip: CGFloat = 0) -> CATransform3D {
        let near = min(1, max(-1, distance))
        let centered = 1 - abs(near)
        // Like the iPod's, the turning cover comes a little closer.
        let lift = 1 + 0.12 * abs(sin(flip * .pi / 2)) * centered
        let scale = (1 - abs(near) * (1 - Self.sideScale)) * lift
        let angle = Double(flip * centered) * 90 - Double(near) * Self.sideAngle
        var turn = CATransform3DIdentity
        turn.m34 = -Self.perspective / side
        turn = CATransform3DRotate(turn, angle * .pi / 180, 0, 1, 0)
        return CATransform3DScale(turn, scale, scale, 1)
    }

    /// The same turn for a view drawn from its top left corner.
    func transform(_ distance: CGFloat) -> CATransform3D {
        let toOrigin = CATransform3DMakeTranslation(-side / 2, -side / 2, 0)
        let back = CATransform3DMakeTranslation(side / 2, side / 2, 0)
        return CATransform3DConcat(CATransform3DConcat(toOrigin, pose(distance)), back)
    }

    /// The covers worth drawing around `position`.
    func visible(around position: CGFloat, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let middle = min(count - 1, max(0, Int(position.rounded())))
        return max(0, middle - reach)..<min(count, middle + reach + 1)
    }
}

struct CoverFlowItem: Identifiable, Equatable {
    let id: String
    /// Resolved into a URL only for the covers in sight.
    let cover: String?
    /// Finds the cover of a playlist listed without one.
    var playlistID: Int?
    let title: String
    let subtitle: String
    let providers: [MusicProvider]
    let target: CoverFlowTarget

    var coverURL: URL? { cover?.resizedImageURL(768) }
}

#if os(iOS)
/// The iPod's row of covers. It draws on black, whatever the app's appearance.
struct CoverFlowView: View {
    let items: [CoverFlowItem]
    /// The cover to start from.
    let initial: String?
    /// Kept free below the row for floating controls.
    var bottomInset: CGFloat = 0
    /// The caption and the play control; hidden while one row turns into another.
    var showsControls = true
    /// The centered cover. Told rather than bound, so passing covers redraws only this view.
    let onFocus: (String) -> Void
    let onPlay: (CoverFlowItem) -> Void
    let onOpen: (CoverFlowItem) -> Void

    @State private var selection: String?
    @State private var selectedIndex = 0
    @GestureState private var isTouching = false
    @State private var isVisible = false
    @State private var position: CGFloat = 0
    @State private var motion = CoverFlowMotion()
    @State private var dragOrigin: CGFloat?
    @State private var isPlaced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    /// Black in dark mode, white in light.
    private var floor: CGFloat { CoverFlowReflection.floor(colorScheme) }

    var body: some View {
        GeometryReader { proxy in
            let geometry = CoverFlowGeometry(size: CGSize(width: proxy.size.width, height: max(1, proxy.size.height - bottomInset)))
            ZStack(alignment: .top) {
                CoverFlowStage(position: position, showsControls: showsControls, items: items, geometry: geometry, motion: motion, floor: floor,
                               onPlay: { index in if items.indices.contains(index) { onPlay(items[index]) } },
                               onTap: tap)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                caption
                    .frame(maxWidth: max(0, proxy.size.width - 160))
                    .padding(.top, geometry.center.y + geometry.side / 2 + 14)
                    .opacity(showsControls ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(drag(geometry))
            #if os(macOS)
            .background(CoverFlowScrollWheel(onScroll: { scroll(by: $0 / geometry.dragStep) }, onEnd: { settle(velocity: 0) },
                                              isEnabled: isVisible))
            #endif
        }
        .background(Color(white: floor))
        .clipped()
        .onAppear {
            isVisible = true
            place()
        }
        .onDisappear {
            isVisible = false
            motion.stop()
        }
        .onChange(of: isTouching) { touching in
            // A cancelled touch never reports its end.
            guard !touching, dragOrigin != nil else { return }
            DispatchQueue.main.async {
                guard dragOrigin != nil else { return }
                dragOrigin = nil
                settle(velocity: 0)
            }
        }
        .onChange(of: items) { _ in place() }
        .accessibilityElement(children: .contain)
        .accessibilityAdjustableAction { direction in
            move(to: motion.target.rounded() + (direction == .increment ? 1 : -1))
        }
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: move(to: motion.target.rounded() - 1)
            case .right: move(to: motion.target.rounded() + 1)
            default: break
            }
        }
        .onKeyPress(.return) {
            if let item = selected { onOpen(item) }
            return .handled
        }
        #endif
    }

    private var selected: CoverFlowItem? { items.indices.contains(selectedIndex) ? items[selectedIndex] : items.first }

    /// Follows the row frame by frame, coasting included, naming each cover as it passes
    /// the center rather than the one the coast will end on.
    private var caption: some View {
        CoverFlowLiveCaption(position: position, items: items)
            .accessibilityElement(children: .combine)
    }

    private var lastIndex: CGFloat { CGFloat(max(0, items.count - 1)) }

    private func place() {
        let start = isPlaced ? selection : initial
        let index = items.firstIndex { $0.id == start } ?? (isPlaced ? Int(min(lastIndex, max(0, motion.target.rounded()))) : 0)
        isPlaced = true
        guard dragOrigin == nil else { return }
        motion.stop()
        setPosition(CGFloat(index))
        motion.rest(at: CGFloat(index))
        publish(CGFloat(index))
    }

    private func tap(_ index: Int) {
        guard items.indices.contains(index) else { return }
        if abs(motion.presented - CGFloat(index)) < 0.5 { onOpen(items[index]) } else { move(to: CGFloat(index)) }
    }

    private func drag(_ geometry: CoverFlowGeometry) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                let origin: CGFloat
                if let dragOrigin {
                    origin = dragOrigin
                } else {
                    // Catching a coast zeroes velocity at the exact visual frame.
                    motion.stop()
                    motion.prepareFeedback()
                    origin = motion.presented
                    dragOrigin = origin
                }
                follow(origin - value.translation.width / geometry.dragStep)
            }
            .onEnded { value in
                dragOrigin = nil
                // SwiftUI predicts a quarter second ahead of the release.
                settle(velocity: -(value.predictedEndTranslation.width - value.translation.width) / geometry.dragStep / 0.25)
            }
    }

    /// Past either end the row follows reluctantly.
    private func follow(_ next: CGFloat) {
        motion.stop()
        let bounded = min(lastIndex, max(0, next))
        let target = bounded + (next - bounded) * 0.25
        setPosition(target)
        motion.jump(to: target)
        motion.tick(count: items.count)
        publish(target)
    }

    private func setPosition(_ next: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = next }
    }

    private func scroll(by delta: CGFloat) { follow(motion.presented - delta) }

    /// Coasts to the cover the release speed reaches.
    private func settle(velocity: CGFloat) {
        let from = motion.presented
        move(to: (from + velocity * 0.22).rounded(), velocity: velocity)
    }

    private func move(to target: CGFloat, velocity: CGFloat? = nil) {
        let target = min(lastIndex, max(0, target))
        let from = motion.presented
        let rawVelocity = velocity ?? motion.velocity
        motion.target = target
        publish(target)
        if reduceMotion {
            follow(target)
            return
        }
        // Soften outward velocity past the ends to match `follow`'s resistance.
        let clampedVelocity: CGFloat
        if (target == 0 && from <= 0 && rawVelocity < 0) || (target == lastIndex && from >= lastIndex && rawVelocity > 0) {
            clampedVelocity = rawVelocity * 0.25
        } else {
            clampedVelocity = max(-28, min(28, rawVelocity))
        }
        let distance = target - from
        if abs(distance) < 0.0001 && abs(clampedVelocity) < 0.001 {
            motion.stop()
            setPosition(target)
            motion.show(target, count: items.count)
            return
        }
        // Critically damped non-additive spring driven directly on display frames,
        // so retargeting preserves exact velocity and catching zeroes it instantly.
        let frequency: Double = abs(distance) > 4 ? 7 : 10
        let count = items.count
        motion.animate(to: target, velocity: clampedVelocity, frequency: frequency) { next in
            setPosition(next)
            motion.show(next, count: count)
        }
    }

    private func publish(_ position: CGFloat) {
        guard !items.isEmpty else { return }
        let index = min(items.count - 1, max(0, Int(position.rounded())))
        let id = items[index].id
        if selectedIndex != index { selectedIndex = index }
        guard selection != id else { return }
        selection = id
        onFocus(id)
    }
}

/// The caption of whichever cover is centered this frame. Driven by the same
/// non-additive spring position as the row, so both always name the same cover.
private struct CoverFlowLiveCaption: View {
    let position: CGFloat
    let items: [CoverFlowItem]

    var body: some View {
        if !items.isEmpty {
            let item = items[min(items.count - 1, max(0, Int(position.rounded())))]
            CoverFlowCaption(title: item.title, subtitle: item.subtitle)
        }
    }
}

/// What the row shows this frame, plus the non-additive critically damped spring
/// driver that coasts and settles it. A new touch stops the driver and takes over.
@MainActor
private final class CoverFlowMotion {
    var presented: CGFloat = 0
    var target: CGFloat = 0
    private(set) var velocity: CGFloat = 0
    private var ticker = CoverFlowTicker()
    private var startTime: CFTimeInterval = 0
    private var startOffset: Double = 0
    private var startVelocity: Double = 0
    private var springFrequency: Double = 10
    private var onStep: ((CGFloat) -> Void)?
    #if os(iOS)
    private var displayLink: CADisplayLink?
    /// Made on first use; SwiftUI builds and drops many of these.
    private lazy var feedback = UISelectionFeedbackGenerator()
    private var lastTick: CFTimeInterval = 0

    private final class DisplayLinkProxy: NSObject {
        private let onTick: (CADisplayLink) -> Void
        init(onTick: @escaping (CADisplayLink) -> Void) { self.onTick = onTick }
        @objc func tick(_ link: CADisplayLink) { onTick(link) }
    }
    #else
    private var timer: Timer?
    #endif

    func jump(to position: CGFloat) {
        stop()
        presented = position
        target = position
    }

    /// Nothing is felt when the row is merely laid out.
    func rest(at position: CGFloat) {
        jump(to: position)
        ticker.index = Int(position.rounded())
    }

    /// The row as drawn this frame, under the finger or coasting.
    func show(_ position: CGFloat, count: Int) {
        presented = position
        tick(count: count)
    }

    func animate(to target: CGFloat, velocity initialVelocity: CGFloat, frequency: Double,
                 onStep: @escaping (CGFloat) -> Void) {
        stop()
        self.target = target
        self.startTime = CACurrentMediaTime()
        self.startOffset = Double(presented - target)
        self.startVelocity = Double(initialVelocity)
        self.springFrequency = frequency
        self.velocity = initialVelocity
        self.onStep = onStep
        #if os(iOS)
        let proxy = DisplayLinkProxy { [weak self] link in
            MainActor.assumeIsolated {
                guard let self else {
                    link.invalidate()
                    return
                }
                self.step()
            }
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        #else
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.step()
            }
        }
        #endif
    }

    func stop() {
        #if os(iOS)
        displayLink?.invalidate()
        displayLink = nil
        #else
        timer?.invalidate()
        timer = nil
        #endif
        velocity = 0
        onStep = nil
    }

    private func step() {
        let elapsed = max(0, CACurrentMediaTime() - startTime)
        let w = springFrequency
        let c1 = startOffset
        let c2 = startVelocity + w * c1
        let decay = exp(-w * elapsed)
        let offset = (c1 + c2 * elapsed) * decay
        let currentVelocity = (startVelocity - w * c2 * elapsed) * decay
        if elapsed >= 3.0 || (abs(offset) < 0.001 && abs(currentVelocity) < 0.01) {
            let finalTarget = target
            let callback = onStep
            stop()
            callback?(finalTarget)
            return
        }
        velocity = CGFloat(currentVelocity)
        onStep?(target + CGFloat(offset))
    }

    func tick(count: Int) {
        guard ticker.passes(presented, count: count) else { return }
        #if os(iOS)
        // A fast coast keeps single clicks apart instead of one long buzz.
        let now = CACurrentMediaTime()
        guard now - lastTick > 0.035 else { return }
        lastTick = now
        DispatchQueue.main.async { [self] in
            feedback.selectionChanged()
            feedback.prepare()
        }
        #endif
    }

    func prepareFeedback() {
        #if os(iOS)
        feedback.prepare()
        #endif
    }
}
#endif

/// Tells when a cover passes the center. A finger resting between two covers does not repeat it.
struct CoverFlowTicker {
    var index = 0

    mutating func passes(_ position: CGFloat, count: Int) -> Bool {
        guard count > 0, abs(position - CGFloat(index)) > 0.55 else { return false }
        let next = min(count - 1, max(0, Int(position.rounded())))
        guard next != index else { return false }
        index = next
        return true
    }
}

#if os(iOS)
private struct CoverFlowStage: View {
    let position: CGFloat
    let showsControls: Bool
    let items: [CoverFlowItem]
    let geometry: CoverFlowGeometry
    let motion: CoverFlowMotion
    let floor: CGFloat
    let onPlay: (Int) -> Void
    let onTap: (Int) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(entries, id: \.item.id) { entry in
                let distance = CGFloat(entry.index) - position
                CoverFlowCover(item: entry.item, side: geometry.side, floor: floor)
                    .equatable()
                    .overlay(Color(white: floor).opacity(geometry.dimming(distance)).allowsHitTesting(false))
                    // Touches go through the turn as well, so overlapping covers take their own.
                    .contentShape(Rectangle())
                    .onTapGesture { onTap(entry.index) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "\(entry.item.title), \(entry.item.subtitle)"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onTap(entry.index) }
                    .overlay(alignment: .topTrailing) {
                        if abs(distance) < 0.5 {
                            CoverFlowPlayButton(target: entry.item.target, side: geometry.side) { onPlay(entry.index) }
                                .opacity(showsControls ? Double(1 - abs(distance) * 2) : 0)
                        }
                    }
                    .projectionEffect(ProjectionTransform(geometry.transform(distance)))
                    .offset(x: geometry.center.x - geometry.side / 2 + geometry.x(distance),
                            y: geometry.center.y - geometry.side / 2)
                    .zIndex(-Double(abs(distance)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var entries: [(index: Int, item: CoverFlowItem)] {
        geometry.visible(around: position, count: items.count).map { ($0, items[$0]) }
    }
}

/// A cover standing on a dark, polished floor. Only its transform changes while
/// the row moves.
private struct CoverFlowCover: View, Equatable {
    let item: CoverFlowItem
    let side: CGFloat
    let floor: CGFloat

    var body: some View {
        VStack(spacing: 1) {
            face
                .overlay(alignment: .topLeading) { CoverPlatformMarks(providers: item.providers) }
            Color(white: floor)
                .frame(width: side, height: side * CoverFlowGeometry.reflectionRatio)
                .overlay(alignment: .top) { face.scaleEffect(x: 1, y: -1) }
                .overlay {
                    LinearGradient(stops: CoverFlowReflection.stops.map {
                                       .init(color: Color(white: floor).opacity($0.opacity), location: $0.location)
                                   },
                                   startPoint: .top, endPoint: .bottom)
                }
                .clipped()
                .allowsHitTesting(false)
        }
        .frame(width: side)
        .background(Color(white: floor))
    }

    private var face: some View {
        CoverFlowArtwork(item: item) {
            ZStack {
                Color(white: CoverFlowReflection.placeholder(floor: floor))
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.2, weight: .medium))
                    .foregroundStyle(Color(white: Double(1 - floor)).opacity(0.25))
            }
        }
        .frame(width: side, height: side)
        .clipped()
    }
}

private struct CoverFlowArtwork<Placeholder: View>: View {
    let item: CoverFlowItem
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var resolved: URL?

    var body: some View {
        CachedAsyncImage(url: item.coverURL ?? resolved, animated: false, placeholder: placeholder)
            .task(id: item.id) {
                guard item.coverURL == nil, let playlistID = item.playlistID else { return }
                let found = await PlaylistArtworkStore.shared.cover(id: playlistID)
                if !Task.isCancelled { resolved = found?.resizedImageURL(768) }
            }
    }
}
#endif
