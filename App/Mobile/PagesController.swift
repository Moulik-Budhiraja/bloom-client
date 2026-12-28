import SwiftUI
import UIKit

/// What a page needs to know from outside. Only the page whose facts change is drawn again.
@MainActor @Observable
final class PagePlace {
    fileprivate(set) var isActive = false
    fileprivate(set) var usesTabs = true
    fileprivate(set) var metrics = Metrics()
    /// Whether the page has stopped moving. What's below its first screen waits for that.
    fileprivate(set) var isSettled = false
}

private struct HostedPage: View {
    let page: Page
    let isRoot: Bool
    let place: PagePlace
    let model: AppModel
    let controls: PlayerControls

    var body: some View {
        Group { if place.usesTabs { PhonePage(page: page, isRoot: isRoot) } else { PageView(page: page) } }
            .environment(\.isActivePage, place.isActive)
            .environment(\.isSettledPage, place.isSettled)
            .environment(\.metrics, place.metrics)
            .environment(\.colorScheme, .dark)
            .environment(model).environment(controls)
            .tint(Theme.ink)
            .ignoresSafeArea()
    }
}

/// Holds every open page as a view of its own. Turning from one to the next moves finished pictures of them, which the system does
/// by itself at the screen's full rate, however busy the app is with what's on them. Which pages there are the controller sees for itself.
struct PagesView: UIViewControllerRepresentable {
    let model: AppModel
    let controls: PlayerControls
    let metrics: Metrics
    let isCovered: Bool
    /// Something fills the whole screen over the pages, so they needn't be drawn at all.
    let isHidden: Bool

    func makeUIViewController(context _: Context) -> PagesController { PagesController(model: model, controls: controls) }
    func updateUIViewController(_ controller: PagesController, context _: Context) { controller.update(self) }
}

final class PagesController: UIViewController {
    @MainActor private final class Sheet {
        let page: Page
        let place = PagePlace()
        let host: UIHostingController<HostedPage>
        init(_ page: Page, _ host: (PagePlace) -> UIHostingController<HostedPage>) { self.page = page; self.host = host(place) }
        var view: UIView { host.view }
    }

    private let model: AppModel
    private let controls: PlayerControls
    private var sheets: [Page.ID: Sheet] = [:]
    /// Pages on their way out.
    private var leaving: [Sheet] = []
    private var front: Page.ID?
    private var wanted: PagesView?
    private var turning: UIViewPropertyAnimator?
    private let swipe = PullRecognizer()
    /// Two fingers on an iPad's trackpad go back as well.
    private let trackpad = PullRecognizer(isTrackpad: true)
    /// Whichever of the two has the page.
    private lazy var hand = swipe
    /// The page under the front one while a finger pulls it away.
    private var under: Sheet?
    /// The page that was just pulled away and is still sliding off.
    private var pulled: Sheet?
    private let dim = UIView()

    init(model: AppModel, controls: PlayerControls) {
        self.model = model
        self.controls = controls
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Theme.background)
        view.clipsToBounds = true
        dim.backgroundColor = .black
        dim.isUserInteractionEnabled = false
        dim.alpha = 0
        for one in [swipe, trackpad] {
            one.mayPull = { [weak self] in self?.canPull == true }
            one.addTarget(self, action: #selector(pull))
            view.addGestureRecognizer(one)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        for sheet in sheets.values where sheet.view.bounds.size != view.bounds.size { fit(sheet) }
        dim.bounds = view.bounds
    }

    private var width: CGFloat { view.bounds.width }
    /// How far the page has to go until it's off the screen.
    private var length: CGFloat { hand.way == .right ? width : view.bounds.height }
    private func fit(_ sheet: Sheet) {
        sheet.view.bounds = CGRect(origin: .zero, size: view.bounds.size)
        sheet.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    // MARK: Following the model

    func update(_ new: PagesView) {
        let isFirst = wanted == nil
        wanted = new
        if isFirst { follow() } else { show() }
    }

    /// SwiftUI can miss that another page has opened, when something else changes at the same time. Then that page would never be seen, so this doesn't wait to be told.
    private func follow() {
        withObservationTracking { _ = (model.pages, model.page, model.usesTabs, model.canGoBack) } onChange: { [weak self] in
            // It says so right before the change.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.follow() } }
        }
        show()
    }

    private func show() {
        guard let wanted else { return }
        loadViewIfNeeded()
        let pages = model.pages, page = model.page, usesTabs = model.usesTabs, isAnimated = model.movesPages
        let known = Set(pages.map(\.id)), before = front.flatMap { sheets[$0] }
        let isNew = sheets[page.id] == nil
        let now = sheets[page.id] ?? make(page)
        sheets[page.id] = now
        view.accessibilityElementsHidden = wanted.isCovered
        view.isHidden = wanted.isHidden
        for sheet in sheets.values {
            let place = sheet.place
            if place.usesTabs != usesTabs { place.usesTabs = usesTabs }
            if place.metrics != wanted.metrics { place.metrics = wanted.metrics }
        }
        for one in [swipe, trackpad] { one.isEnabled = model.canGoBack && !wanted.isCovered || one.state == .changed }
        // What's playing can also be pulled down, as in every other player.
        swipe.ways = now.page.route == .nowPlaying ? [.right, .down] : [.right]
        let isTurning = before !== now
        let gone = sheets.values.filter { !known.contains($0.page.id) }
        for sheet in gone {
            sheets[sheet.page.id] = nil
            // It has nothing to say about the page that's open now while it's on its way out.
            if sheet.place.isActive { sheet.place.isActive = false }
        }
        front = page.id
        for sheet in sheets.values {
            let isActive = sheet === now && !wanted.isCovered
            if sheet.place.isActive != isActive { sheet.place.isActive = isActive }
        }
        guard isTurning || !gone.isEmpty else { return }
        // The finger has already done this one.
        if let pulled, before === pulled, gone.contains(where: { $0 === pulled }), now === under {
            for sheet in gone where sheet !== pulled { remove(sheet) }
            return self.pulled = nil
        }
        // A song can also end further back in the stack, leaving both pages of the swipe in place.
        if !isTurning, let under, known.contains(under.page.id) {
            for sheet in gone { remove(sheet) }
            return
        }
        // The page under the finger left by itself, as it does when the music stops. Letting go mustn't take away the one after it.
        if isTurning, under != nil, [.began, .changed].contains(hand.state) {
            settle()
            hand.isEnabled = false
            hand.isEnabled = model.canGoBack && !wanted.isCovered
        }
        finishTurning()
        // A new page is drawn before it starts to move, so that nothing has to be built on the way.
        if isNew { fit(now); now.view.layoutIfNeeded() }
        let isBack = gone.contains { $0 === before }
        // From one tab or library to another nothing slides, because neither is over the other.
        let fades = !isAnimated && usesTabs
        guard isTurning, let before, view.window != nil, fades || isAnimated && (isNew || isBack) else {
            for sheet in gone where sheet !== now { remove(sheet) }
            return settle()
        }
        for sheet in gone where sheet !== before { remove(sheet) }
        if isBack { leaving = [before] }
        turn(from: before, to: now, isBack: isBack && !fades, slides: usesTabs && !fades)
    }

    private func make(_ page: Page) -> Sheet {
        let sheet = Sheet(page) { place in
            place.usesTabs = model.usesTabs
            if let wanted {
                place.metrics = wanted.metrics
                place.isActive = page.id == model.page.id && !wanted.isCovered
            }
            let host = UIHostingController(rootView: HostedPage(page: page, isRoot: model.isRoot(page), place: place, model: model, controls: controls))
            // The pages make room for the clock by themselves.
            host.safeAreaRegions = []
            return host
        }
        sheet.view.backgroundColor = UIColor(Theme.background)
        // The artwork behind what's playing is wider than the page, and would be seen beside it while the page moves.
        sheet.view.clipsToBounds = true
        addChild(sheet.host)
        fit(sheet)
        view.addSubview(sheet.view)
        sheet.host.didMove(toParent: self)
        return sheet
    }

    private func remove(_ sheet: Sheet) {
        sheet.host.willMove(toParent: nil)
        sheet.view.removeFromSuperview()
        sheet.host.removeFromParent()
    }

    // MARK: Turning

    private static func spring(_ velocity: CGFloat = 0) -> UISpringTimingParameters {
        // Critically damped, with a response of 0.32 s.
        let speed = 2 * Double.pi / 0.32
        return UISpringTimingParameters(mass: 1, stiffness: speed * speed, damping: 2 * speed, initialVelocity: CGVector(dx: velocity, dy: 0))
    }

    /// Slides on a phone and fades everywhere else.
    private func turn(from old: Sheet, to new: Sheet, isBack: Bool, slides: Bool) {
        let top = isBack ? old : new, below = isBack ? new : old
        view.bringSubviewToFront(top.view)
        below.view.isHidden = false
        top.view.isHidden = false
        new.place.isSettled = new.place.isSettled || isBack
        let animator: UIViewPropertyAnimator
        if slides {
            place(dim, over: below)
            if isBack { below.view.transform = CGAffineTransform(translationX: -width * 0.28, y: 0) } else { top.view.transform = CGAffineTransform(translationX: width, y: 0) }
            dim.alpha = isBack ? 0.35 : 0
            animator = UIViewPropertyAnimator(duration: 0, timingParameters: Self.spring())
            animator.addAnimations { [self] in
                top.view.transform = isBack ? CGAffineTransform(translationX: width, y: 0) : .identity
                below.view.transform = isBack ? .identity : CGAffineTransform(translationX: -width * 0.28, y: 0)
                dim.alpha = isBack ? 0 : 0.35
            }
        } else {
            if !isBack { top.view.alpha = 0 }
            animator = UIViewPropertyAnimator(duration: Motion.turning, curve: .easeOut) { top.view.alpha = isBack ? 0 : 1 }
        }
        animator.isUserInteractionEnabled = true
        start(animator)
    }

    private func start(_ animator: UIViewPropertyAnimator) {
        animator.addCompletion { [weak self, weak animator] _ in if let self, turning === animator { turning = nil; settle() } }
        turning = animator
        animator.startAnimation()
    }

    private func place(_ dim: UIView, over sheet: Sheet) {
        dim.frame = view.bounds
        dim.transform = .identity
        view.insertSubview(dim, aboveSubview: sheet.view)
    }

    /// Something else is about to happen, so what's still moving is there at once.
    private func finishTurning() {
        guard let turning else { return }
        self.turning = nil
        turning.stopAnimation(true)
        settle()
    }

    /// Only the page in front stays on the screen. The others keep everything they had.
    private func settle() {
        for sheet in leaving { remove(sheet) }
        leaving = []
        under = nil
        pulled = nil
        dim.removeFromSuperview()
        // On an iPad nothing gets dark when a page is pulled to the right.
        dim.alpha = 0
        for sheet in sheets.values {
            let isFront = sheet.page.id == front
            sheet.view.transform = .identity
            sheet.view.alpha = 1
            sheet.view.isHidden = !isFront
            sheet.view.isUserInteractionEnabled = true
            if isFront, !sheet.place.isSettled { sheet.place.isSettled = true }
        }
    }

    // MARK: Pulling a page away

    private var canPull: Bool { model.canGoBack && front == model.page.id && wanted?.isCovered == false && (turning == nil || turning?.state == .active) }

    @objc private func pull(_ swipe: PullRecognizer) {
        guard let top = front.flatMap({ sheets[$0] }), let state = swipe.step() else { return }
        hand = swipe
        let way = swipe.moved / max(1, length)
        switch state {
        case .began:
            finishTurning()
            // A picture that's still on its way back into the page is there at once.
            if model.enlarged != nil { model.enlarged = nil }
            guard model.stack.count > 1 else { return }
            let page = model.stack[model.stack.count - 2]
            // A page that was opened from outside may never have been on the screen.
            let below = sheets[page.id] ?? make(page)
            sheets[page.id] = below
            below.place.isActive = false
            under = below
            view.bringSubviewToFront(top.view)
            place(dim, over: below)
            below.view.isHidden = false
            top.view.isUserInteractionEnabled = false
            Platform.endEditing()
            fallthrough
        case .changed: drag(top, way)
        case .ended: finish(top, way, swipe.speed, leaves: swipe.leaves(of: length))
        case .cancelled, .failed: if under != nil { finish(top, way, 0, leaves: false) }
        default: break
        }
    }

    private func drag(_ top: Sheet, _ way: CGFloat) {
        guard let under else { return }
        let slides = model.usesTabs
        guard hand.way == .right else {
            top.view.transform = CGAffineTransform(translationX: 0, y: way * length)
            return dim.alpha = 0.35 * (1 - way)
        }
        top.view.transform = CGAffineTransform(translationX: way * width, y: 0)
        guard slides else { return }
        under.view.transform = CGAffineTransform(translationX: (way - 1) * width * 0.28, y: 0)
        dim.alpha = 0.35 * (1 - way)
    }

    private func finish(_ top: Sheet, _ way: CGFloat, _ velocity: CGFloat, leaves: Bool) {
        guard let under else { return }
        // The model may have moved on before its next update reaches this controller.
        guard top.page == model.page, under.page == model.stack.dropLast().last else { return settle() }
        let left = (leaves ? 1 - way : way) * length
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: Self.spring(left > 1 ? min(30, max(-30, (leaves ? velocity : -velocity) / left)) : 0))
        animator.addAnimations { [self] in drag(top, leaves ? 1 : 0) }
        start(animator)
        // The page under it is the one that's open from here on, so a tap that comes before it's all over is for that one.
        if leaves { pulled = top; leaving = [top]; model.finishSwipe() }
    }

    /// Two fingers drawing a Z with VoiceOver go back too.
    override func accessibilityPerformEscape() -> Bool {
        guard wanted?.isCovered == false, model.goesBack else { return super.accessibilityPerformEscape() }
        model.back()
        return true
    }
}
