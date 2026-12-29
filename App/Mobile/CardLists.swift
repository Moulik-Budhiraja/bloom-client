import SwiftUI
import UIKit

/// The cards of one list: which there are, what's on them and what happens when they're touched.
@MainActor
final class CardList: NSObject, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    private let model: AppModel
    /// Only what can be seen has its page fetched ahead of time.
    private let titles: SeenTitles
    private var metrics = Metrics()
    private var isOnArt = false
    private(set) var size: CardSize?
    private(set) var count = 0
    private var ids: [AnyHashable]?
    private var card: (Int) -> Card? = { _ in nil }
    /// The section the cards are in, for a list with something above them.
    private let section: Int
    private let registration = UICollectionView.CellRegistration<CardCell, Item> { _, _, _ in }
    private var ahead: [URL: Task<Void, Never>] = [:]
    /// Hiding a page doesn't end display of the cells in its collections.
    private var displayed: [Int: CardCell] = [:]
    private var isActive = true
    private weak var view: UICollectionView?
    /// Draws whatever is above the cards.
    var header: ((UICollectionView, IndexPath) -> UICollectionViewCell)?
    var scrolled: ((UIScrollView) -> Void)?
    /// Told which places are in view, whenever more come into it.
    var looked: ((Range<Int>) -> Void)?
    private var isLooking = false

    init(_ model: AppModel, _ titles: SeenTitles, section: Int = 0) {
        self.model = model
        self.titles = titles
        self.section = section
    }

    func attach(_ view: UICollectionView) {
        self.view = view
        view.dataSource = self
        view.delegate = self
        view.prefetchDataSource = self
        view.backgroundColor = .clear
        view.clipsToBounds = false
        view.contentInsetAdjustmentBehavior = .never
        view.showsHorizontalScrollIndicator = false
    }

    /// Takes in what the list holds now. Only a list that has become a different one is built again.
    func update(count: Int, ids: [AnyHashable]?, size: CardSize, metrics: Metrics, isOnArt: Bool, fades: Bool, isActive: Bool = true, card: @escaping (Int) -> Card?) {
        let isNew = self.count != count || self.ids != ids || self.size != size
        self.count = count
        self.ids = ids
        self.size = size
        self.metrics = metrics
        self.isOnArt = isOnArt
        self.card = card
        self.isActive = isActive
        if !isActive || isNew {
            for task in ahead.values { task.cancel() }
            ahead.removeAll()
            for cell in displayed.values { cell.isInView = false }
        }
        guard let view else { return }
        guard isNew else { return refresh(fades) }
        // What's on the screen turns into what comes next, instead of being swapped for it.
        if fades, view.window != nil { view.layer.fadeOver() }
        // The cards are put in their places here, or a change that's animated would have them fly in from a corner.
        UIView.performWithoutAnimation { view.reloadData(); if fades { view.layoutIfNeeded() } }
    }

    private func refresh(_ fades: Bool) {
        guard let size else { return }
        for (index, cell) in displayed {
            // The title may have changed while the page was covered.
            cell.show(face(index), size, isOnArt: isOnArt, fades: fades)
            cell.isInView = isActive
            titles.set(item(index), at: index)
        }
    }

    private func face(_ index: Int) -> CardFace? { index < count ? card(index).map { CardFace($0, model, metrics) } : nil }

    private func item(_ index: Int) -> Item? { index < count ? card(index)?.item : nil }

    // MARK: Cells

    func numberOfSections(in _: UICollectionView) -> Int { section + 1 }
    func collectionView(_: UICollectionView, numberOfItemsInSection section: Int) -> Int { section == self.section ? count : 1 }

    func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        if path.section != section, let header { return header(view, path) }
        let cell = view.dequeueConfiguredReusableCell(using: registration, for: path, item: Item(id: ""))
        if let size { cell.show(face(path.item), size, isOnArt: isOnArt) }
        cell.pressed = { [weak self] in self.flatMap { list in list.card(path.item).map { if $0.plays || $0.item.isAudio || ($0.item.type == "Video" && $0.item.extraType != nil) { list.model.prefetcher.press($0.item, whilePlaying: $0.item.isAudio) } } } }
        cell.hovered = { [weak self] isOver in self.flatMap { list in list.card(path.item).map { list.model.prefetcher.point(at: $0.item, isOver, plays: $0.plays || $0.item.isAudio || ($0.item.type == "Video" && $0.item.extraType != nil)) } } }
        cell.activated = { [weak self] in self.flatMap { list in list.card(path.item)?.tap(picture: true, list.model) } }
        return cell
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
        guard path.section == section, let cell = cell as? CardCell else { return }
        titles.set(item(path.item), at: path.item)
        // It may have been made ahead of time and changed since.
        if let size { cell.show(face(path.item), size, isOnArt: isOnArt) }
        displayed[path.item] = cell
        cell.isInView = isActive
        look()
    }
    func collectionView(_: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
        guard path.section == section, let cell = cell as? CardCell else { return }
        cell.isInView = false
        guard displayed[path.item] === cell else { return }
        displayed[path.item] = nil
        titles.set(nil, at: path.item)
    }

    /// Cards come one by one, so this waits until all of them are there.
    private func look() {
        guard looked != nil, !isLooking else { return }
        isLooking = true
        Task {
            isLooking = false
            let places = view?.indexPathsForVisibleItems.filter { $0.section == section }.map(\.item) ?? []
            if let first = places.min(), let last = places.max() { looked?(first ..< last + 1) }
        }
    }

    // MARK: What's about to come into view

    func collectionView(_: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
        guard isActive else { return }
        for path in paths where path.section == section && path.item < count {
            guard let url = card(path.item)?.url(model, metrics), ImageLoader.cached(url) == nil, ahead[url] == nil else { continue }
            ahead[url] = Task { [weak self] in
                _ = await ImageLoader.shared.image(url, .soon)
                if !Task.isCancelled { self?.ahead[url] = nil }
            }
        }
    }

    func collectionView(_: UICollectionView, cancelPrefetchingForItemsAt paths: [IndexPath]) {
        for path in paths where path.section == section && path.item < count { if let url = card(path.item)?.url(model, metrics) { ahead.removeValue(forKey: url)?.cancel() } }
    }

    // MARK: Touch

    func collectionView(_: UICollectionView, shouldHighlightItemAt path: IndexPath) -> Bool { path.section == section }

    func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        view.deselectItem(at: path, animated: false)
        guard path.section == section, let card = card(path.item) else { return }
        card.tap(picture: (view.cellForItem(at: path) as? CardCell)?.isOnPicture ?? true, model)
    }

    func collectionView(_: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point _: CGPoint) -> UIContextMenuConfiguration? {
        guard let path = paths.first, path.section == section, let card = card(path.item), card.hasMenu else { return nil }
        let model = model
        return UIContextMenuConfiguration(identifier: path as NSIndexPath) { _ in Self.menu(card, model) }
    }

    func collectionView(_ view: UICollectionView, contextMenuConfiguration _: UIContextMenuConfiguration, highlightPreviewForItemAt path: IndexPath) -> UITargetedPreview? { (view.cellForItem(at: path) as? CardCell)?.preview }
    func collectionView(_ view: UICollectionView, contextMenuConfiguration _: UIContextMenuConfiguration, dismissalPreviewForItemAt path: IndexPath) -> UITargetedPreview? { (view.cellForItem(at: path) as? CardCell)?.preview }

    /// The same menu as `ItemMenu`.
    private static func menu(_ card: Card, _ model: AppModel) -> UIMenu {
        func entry(_ action: ItemAction) -> UIMenuElement {
            if let children = action.children { return UIMenu(title: action.title, children: children.map(entry)) }
            return UIAction(title: action.title, attributes: action.title == "Delete" ? .destructive : []) { _ in action.run() }
        }
        let items = card.menuItems(model)
        guard items.count == 1 else { return UIMenu(children: model.selectionActions.map(entry)) }
        var groups = [UIMenu(options: .displayInline, children: model.actions(for: items[0], plays: card.plays && !card.isCurrent, extra: card.extra).map(entry))]
        if model.selection.isEmpty, card.canSelect { groups.append(UIMenu(options: .displayInline, children: [UIAction(title: "Select") { _ in model.toggleSelection(items[0]) }])) }
        return UIMenu(children: groups)
    }

    func scrollViewDidScroll(_ view: UIScrollView) { scrolled?(view) }

    /// A page at its top stays there when its cards change size. The system would keep the cards where they are and move what's over them out of view.
    func collectionView(_ view: UICollectionView, targetContentOffsetForProposedContentOffset proposed: CGPoint) -> CGPoint {
        section == 1 && view.contentOffset.y <= -view.contentInset.top ? view.contentOffset : proposed
    }
}

/// What a card can show changes in these places, and everything that shows cards has to notice.
@MainActor private func watchCards(_ model: AppModel) {
    _ = model.userData
    _ = model.requests.statusRevision
    _ = model.requests.library
    _ = model.selection
    _ = model.preferences.showsNames
    _ = model.preferences.showsWatchedMarks
    _ = Downloads.shared.isComing("")
}

// MARK: - A row

struct CardStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.softInk) private var soft
    let ids: [AnyHashable]
    /// The card to start at.
    var start: Int?
    let width: CGFloat
    let cell: (Int) -> Card
    @State private var titles = SeenTitles()

    var body: some View {
        let _ = watchCards(model)
        let size = CardSize(ids.isEmpty ? nil : cell(0), width: width, model, metrics)
        Strip(model: model, ids: ids, start: start, size: size, metrics: metrics, isOnArt: soft != Theme.soft, titles: titles, cell: cell)
            // The cards fade in where they belong. A line that grew into its height would have them slide there.
            .frame(height: ids.isEmpty ? 0 : size.height).animation(nil, value: ids.isEmpty)
            .fetchesPages(of: titles, isRow: true)
    }

    private struct Strip: UIViewRepresentable {
        let model: AppModel
        let ids: [AnyHashable]
        let start: Int?
        let size: CardSize
        let metrics: Metrics
        let isOnArt: Bool
        let titles: SeenTitles
        let cell: (Int) -> Card

        @MainActor final class Coordinator {
            let list: CardList
            var start: Int?
            var ids: [AnyHashable] = []
            init(_ model: AppModel, _ titles: SeenTitles) { list = CardList(model, titles) }
        }

        func makeCoordinator() -> Coordinator { Coordinator(model, titles) }

        func makeUIView(context: Context) -> StripView {
            let view = StripView()
            context.coordinator.list.attach(view)
            return view
        }

        func updateUIView(_ view: StripView, context: Context) {
            let known = context.coordinator
            view.line.itemSize = CGSize(width: size.width, height: size.height)
            view.line.minimumLineSpacing = metrics.gap
            let inset = UIEdgeInsets(top: 0, left: metrics.margin, bottom: 0, right: metrics.margin)
            if view.contentInset != inset { view.contentInset = inset; view.contentOffset.x = -inset.left }
            known.list.update(count: ids.count, ids: ids, size: size, metrics: metrics, isOnArt: isOnArt, fades: context.transaction.animation != nil, isActive: context.environment.isActivePage, card: cell)
            if start != known.start || start != nil && known.ids.isEmpty { view.start = start }
            known.start = start
            known.ids = ids
        }
    }
}

/// A line of cards that scrolls sideways.
private final class StripView: UICollectionView {
    let line = UICollectionViewFlowLayout()
    /// Where to begin once there's a size to work it out with.
    var start: Int? { didSet { setNeedsLayout() } }

    init() {
        line.scrollDirection = .horizontal
        super.init(frame: .zero, collectionViewLayout: line)
        alwaysBounceHorizontal = true
        scrollsToTop = false
        decelerationRate = .normal
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        if let start, bounds.width > 0 {
            self.start = nil
            let step = line.itemSize.width + line.minimumLineSpacing
            let length = CGFloat(numberOfItems(inSection: 0)) * step - line.minimumLineSpacing
            contentOffset.x = max(-contentInset.left, min(CGFloat(start) * step - contentInset.left, length + contentInset.right - bounds.width))
        }
        super.layoutSubviews()
    }
}

// MARK: - A short grid

extension Metrics {
    /// How many cards fit beside each other, and how wide that makes them.
    func columns(_ minimum: CGFloat, in width: CGFloat) -> (count: Int, width: CGFloat, gap: CGFloat) {
        let least = isCompact ? minimum * 0.8 : minimum, gap: CGFloat = isCompact ? 12 : gap
        let count = max(1, Int((width + gap) / (least + gap)))
        return (count, ((width - gap * CGFloat(count - 1)) / CGFloat(count)).rounded(.down), gap)
    }
}

/// A grid that's a part of a page, with all of its cards at once.
struct CardBlock: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    let ids: [AnyHashable]
    let minimum: CGFloat
    let cell: (Int) -> Card
    @State private var titles = SeenTitles()

    var body: some View {
        let _ = watchCards(model)
        let room = metrics.columns(minimum, in: metrics.width - 2 * metrics.margin)
        let size = CardSize(ids.isEmpty ? nil : cell(0), width: room.width, model, metrics), rows = (ids.count + room.count - 1) / room.count
        Block(model: model, ids: ids, size: size, metrics: metrics, gap: room.gap, titles: titles, cell: cell)
            .frame(height: rows == 0 ? 0 : CGFloat(rows) * (size.height + metrics.gridSpacing) - metrics.gridSpacing).animation(nil, value: rows)
            .fetchesPages(of: titles)
    }

    private struct Block: UIViewRepresentable {
        let model: AppModel
        let ids: [AnyHashable]
        let size: CardSize
        let metrics: Metrics
        let gap: CGFloat
        let titles: SeenTitles
        let cell: (Int) -> Card

        func makeCoordinator() -> CardList { CardList(model, titles) }

        func makeUIView(context: Context) -> UICollectionView {
            let view = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
            context.coordinator.attach(view)
            view.isScrollEnabled = false
            view.scrollsToTop = false
            return view
        }

        func updateUIView(_ view: UICollectionView, context: Context) {
            let grid = view.collectionViewLayout as! UICollectionViewFlowLayout
            grid.itemSize = CGSize(width: size.width, height: size.height)
            grid.minimumInteritemSpacing = gap
            grid.minimumLineSpacing = metrics.gridSpacing
            context.coordinator.update(count: ids.count, ids: ids, size: size, metrics: metrics, isOnArt: false, fades: context.transaction.animation != nil, isActive: context.environment.isActivePage, card: cell)
        }
    }
}

// MARK: - A page that's a grid

struct CardPage<Header: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.metrics) private var metrics
    @Environment(\.isActivePage) private var isActive
    @Environment(\.pageGlass) private var pageGlass
    let count: Int
    let ids: [String]?
    let minimum: CGFloat
    let shape: Artwork.Shape
    let goTo: GridPlace?
    let looked: ((Range<Int>) -> Void)?
    let header: Header
    let cell: (Int) -> Card?
    @State private var titles = SeenTitles()

    var body: some View {
        let _ = watchCards(model)
        let room = metrics.columns(minimum, in: metrics.width - 2 * metrics.margin)
        let size = CardSize(count == 0 ? nil : cell(0), shape: shape, width: room.width, model, metrics)
        Grid(page: self, model: model, size: size, columns: room.count, gap: room.gap, metrics: metrics, isActive: isActive, glass: pageGlass,
             foot: model.footerHeight + (metrics.isCompact ? 34 : 70), top: model.topRequests, asked: goTo?.asked ?? 0)
            .fetchesPages(of: titles)
    }

    private struct Grid: UIViewRepresentable {
        let page: CardPage
        let model: AppModel
        let size: CardSize
        let columns: Int
        let gap: CGFloat
        let metrics: Metrics
        let isActive: Bool
        let glass: PageGlass?
        let foot: CGFloat
        let top: Int
        let asked: Int

        @MainActor final class Coordinator {
            let list: CardList
            var shown: Grid?
            /// How far the page has scrolled under its bar.
            var amount = 0.0
            var environment = EnvironmentValues()
            weak var header: HeaderCell?
            init(_ model: AppModel, _ titles: SeenTitles) { list = CardList(model, titles, section: 1) }
        }

        func makeCoordinator() -> Coordinator { Coordinator(model, page.titles) }

        func makeUIView(context: Context) -> UICollectionView {
            let known = context.coordinator
            let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
            known.list.attach(view)
            view.selfSizingInvalidation = .enabledIncludingConstraints
            view.keyboardDismissMode = .onDrag
            view.alwaysBounceVertical = true
            view.indicatorStyle = .white
            let registration = UICollectionView.CellRegistration<HeaderCell, Int> { [weak known] cell, _, _ in
                guard let known, let shown = known.shown else { return }
                known.header = cell
                cell.show(shown.top(known.environment))
            }
            known.list.header = { view, path in view.dequeueConfiguredReusableCell(using: registration, for: path, item: 0) }
            known.list.scrolled = { [weak known] view in
                guard let known, let shown = known.shown else { return }
                let amount = (min(1, max(0, Double(view.contentOffset.y + view.contentInset.top) / 60)) * 20).rounded() / 20
                guard amount != known.amount else { return }
                known.amount = amount
                shown.glass?.amount = amount
                if shown.isActive { shown.model.barGlass = amount }
            }
            return view
        }

        func updateUIView(_ view: UICollectionView, context: Context) {
            let known = context.coordinator, before = known.shown
            known.shown = self
            known.environment = context.environment
            if before == nil || before?.size != size || before?.columns != columns || before?.metrics != metrics { view.setCollectionViewLayout(layout, animated: false) }
            if view.contentInset.bottom != foot { view.contentInset.bottom = foot }
            known.list.looked = page.looked
            known.list.update(count: page.count, ids: page.ids, size: size, metrics: metrics, isOnArt: false, fades: context.transaction.animation != nil, isActive: isActive, card: page.cell)
            if let cell = known.header {
                cell.show(top(context.environment), fades: context.transaction.animation != nil)
                if context.transaction.animation != nil { UIView.animate(springDuration: 0.34, bounce: 0, options: .allowUserInteraction) { view.layoutIfNeeded() } }
            }
            guard let before else { return }
            if isActive, !before.isActive { model.barGlass = known.amount }
            if top != before.top, isActive { view.setContentOffset(CGPoint(x: 0, y: -view.contentInset.top), animated: true) }
            if asked != before.asked, let place = page.goTo?.index, place < page.count { view.scrollToItem(at: IndexPath(item: place, section: 1), at: .centeredVertically, animated: false) }
        }

        private func top(_ environment: EnvironmentValues) -> AnyView {
            AnyView(page.header.padding(.top, metrics.bar + (metrics.isCompact ? 14 : 34)).environment(\.self, environment))
        }

        private var layout: UICollectionViewLayout {
            let margin = metrics.margin, columns = columns, gap = gap, height = size.height, spacing = metrics.gridSpacing
            return UICollectionViewCompositionalLayout { section, _ in
                guard section == 1 else {
                    let whole = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(120))
                    let found = NSCollectionLayoutSection(group: .vertical(layoutSize: whole, subitems: [NSCollectionLayoutItem(layoutSize: whole)]))
                    found.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: margin, bottom: 22, trailing: margin)
                    return found
                }
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .fractionalHeight(1)))
                let line = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)), repeatingSubitem: item, count: columns)
                line.interItemSpacing = .fixed(gap)
                let found = NSCollectionLayoutSection(group: line)
                found.interGroupSpacing = spacing
                found.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: margin, bottom: 0, trailing: margin)
                return found
            }
        }
    }
}

/// What's over a grid. The system's own way of putting such a view into a list makes room for the clock, which the pages have already done.
final class HeaderCell: UICollectionViewCell {
    private let host = UIHostingController(rootView: AnyView(EmptyView()))

    override init(frame: CGRect) {
        super.init(frame: frame)
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(host.view)
        NSLayoutConstraint.activate([host.view.topAnchor.constraint(equalTo: contentView.topAnchor), host.view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                                     host.view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), host.view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)])
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    func show(_ content: AnyView, fades: Bool = false) {
        if fades { host.view.layer.fadeOver() }
        host.rootView = content
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            // The page would keep the header of every grid it has shown.
            host.willMove(toParent: nil)
            return host.removeFromParent()
        }
        guard host.parent == nil else { return }
        var next: UIResponder? = superview
        while let known = next, !(known is UIViewController) { next = known.next }
        guard let page = next as? UIViewController else { return }
        page.addChild(host)
        host.didMove(toParent: page)
    }
}
