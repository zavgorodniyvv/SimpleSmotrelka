import AppKit
import QuickLookThumbnailing

// MARK: - Дерево папок

final class FolderNode {
	let url: URL
	let name: String
	let icon: NSImage
	private(set) var children: [FolderNode]?

	init(url: URL, name: String? = nil, icon: NSImage? = nil) {
		self.url = url
		self.name = name ?? FileManager.default.displayName(atPath: url.path)
		self.icon = icon ?? FolderNode.folderIcon
		self.icon.size = NSSize(width: 16, height: 16)
	}

	static let folderIcon: NSImage = {
		let i = NSWorkspace.shared.icon(for: .folder)
		i.size = NSSize(width: 16, height: 16)
		return i
	}()

	var isLoadedAndEmpty: Bool { children?.isEmpty == true }

	func loadChildren() -> [FolderNode] {
		if let c = children { return c }
		let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
		let items = (try? FileManager.default.contentsOfDirectory(
			at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
		let c = items.filter {
			let v = try? $0.resourceValues(forKeys: Set(keys))
			return v?.isDirectory == true && v?.isPackage != true
		}
		.map { FolderNode(url: $0) }
		.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
		children = c
		return c
	}

	/// Дочерняя папка по имени на диске; если её нет в списке (скрытая) — добавляем.
	func child(named comp: String) -> FolderNode {
		let kids = loadChildren()
		let k = comp.precomposedStringWithCanonicalMapping
		if let f = kids.first(where: { $0.url.lastPathComponent.precomposedStringWithCanonicalMapping == k }) {
			return f
		}
		let n = FolderNode(url: url.appendingPathComponent(comp, isDirectory: true))
		children = (kids + [n]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
		return n
	}

	func reset() { children = nil }
}

// MARK: - Сетка миниатюр

final class ThumbCellView: NSView {
	let imageView = NSImageView()
	let label = NSTextField(labelWithString: "")
	var selected = false { didSet { updateLook() } }

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.cornerRadius = 8
		imageView.imageScaling = .scaleProportionallyUpOrDown
		imageView.animates = false
		label.font = .systemFont(ofSize: 11)
		label.alignment = .center
		label.lineBreakMode = .byTruncatingMiddle
		label.textColor = .labelColor
		addSubview(imageView)
		addSubview(label)
	}

	required init?(coder: NSCoder) { fatalError() }

	override func layout() {
		super.layout()
		let b = bounds
		label.frame = NSRect(x: 4, y: 3, width: b.width - 8, height: 16)
		imageView.frame = NSRect(x: 6, y: 22, width: b.width - 12, height: b.height - 28)
	}

	override func viewDidChangeEffectiveAppearance() {
		super.viewDidChangeEffectiveAppearance()
		updateLook()
	}

	private func updateLook() {
		effectiveAppearance.performAsCurrentDrawingAppearance {
			layer?.backgroundColor = selected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : nil
		}
	}

	// Клики обрабатывает сама сетка.
	override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ThumbItem: NSCollectionViewItem {
	static let id = NSUserInterfaceItemIdentifier("thumb")
	var url: URL?
	var request: QLThumbnailGenerator.Request?
	var cell: ThumbCellView { view as! ThumbCellView }

	override func loadView() { view = ThumbCellView(frame: .zero) }

	override var isSelected: Bool { didSet { cell.selected = isSelected } }

	override func prepareForReuse() {
		super.prepareForReuse()
		if let r = request { Thumbnailer.shared.cancel(r) }
		request = nil
		url = nil
		cell.imageView.image = nil
	}
}

final class ThumbGridView: NSCollectionView {
	var onClickItem: ((Int) -> Void)?

	// Щелчок по миниатюре срабатывает сразу, даже если окно было неактивным.
	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	override func mouseDown(with event: NSEvent) {
		let p = convert(event.locationInWindow, from: nil)
		// indexPathForItem(at:) опирается на hitTest ячеек, а они прозрачны для мыши — ищем по рамкам.
		let ip = indexPathsForVisibleItems().first { layoutAttributesForItem(at: $0)?.frame.contains(p) == true }
		Log.write("grid mouseDown item=\(ip?.item ?? -1) clicks=\(event.clickCount)")
		super.mouseDown(with: event)
		if let ip, event.clickCount == 1 {
			selectionIndexPaths = [ip]
			onClickItem?(ip.item)
		}
	}
}

// MARK: - Окно: слева дерево, справа миниатюры

final class BrowserController: NSObject, NSWindowDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate,
	NSCollectionViewDataSource, NSCollectionViewDelegate
{
	let window: NSWindow
	var onOpen: (([URL], Int) -> Void)?
	var onClose: (() -> Void)?

	private let outline = NSOutlineView()
	private let grid = ThumbGridView()
	private let layout = NSCollectionViewFlowLayout()
	private let status = NSTextField(labelWithString: "")
	private let slider = NSSlider()
	private var roots: [FolderNode] = []
	private(set) var folder: URL?
	private(set) var files: [URL] = []
	private var suppressSelection = false
	private var watcher: DispatchSourceFileSystemObject?
	private var rescanWork: DispatchWorkItem?

	private var thumbSide: CGFloat {
		didSet { UserDefaults.standard.set(Double(thumbSide), forKey: "thumbSize") }
	}

	override init() {
		let saved = UserDefaults.standard.double(forKey: "thumbSize")
		thumbSide = saved > 0 ? CGFloat(saved) : 160
		window = NSWindow(
			contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
			styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered, defer: false)
		super.init()
		window.isReleasedWhenClosed = false
		window.minSize = NSSize(width: 600, height: 400)
		window.delegate = self
		window.title = "SimpleSmotrelka"
		window.tabbingMode = .disallowed
		buildUI()
		window.center()
		window.setFrameAutosaveName("SmotrelkaBrowser")
		buildRoots()
	}

	private func buildUI() {
		let split = NSSplitView()
		split.isVertical = true
		split.dividerStyle = .thin
		split.autosaveName = "SmotrelkaSplit"

		// Слева — дерево.
		let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
		col.resizingMask = .autoresizingMask
		outline.addTableColumn(col)
		outline.outlineTableColumn = col
		outline.headerView = nil
		outline.style = .sourceList
		outline.rowSizeStyle = .default
		outline.dataSource = self
		outline.delegate = self
		outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
		outline.autoresizesOutlineColumn = false
		outline.indentationPerLevel = 12
		let left = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: 800))
		left.documentView = outline
		left.hasVerticalScroller = true
		left.autohidesScrollers = true
		left.drawsBackground = false
		outline.sizeLastColumnToFit()

		// Справа — миниатюры и строка состояния.
		let right = NSView(frame: NSRect(x: 0, y: 0, width: 940, height: 800))
		let bar = NSView(frame: NSRect(x: 0, y: 0, width: 940, height: 30))
		bar.autoresizingMask = [.width]
		status.frame = NSRect(x: 12, y: 7, width: 700, height: 16)
		status.autoresizingMask = [.width]
		status.lineBreakMode = .byTruncatingHead
		status.textColor = .secondaryLabelColor
		status.font = .systemFont(ofSize: 11)
		slider.frame = NSRect(x: 940 - 170, y: 5, width: 150, height: 20)
		slider.autoresizingMask = [.minXMargin]
		slider.minValue = 80
		slider.maxValue = 400
		slider.doubleValue = Double(thumbSide)
		slider.controlSize = .small
		slider.target = self
		slider.action = #selector(sliderMoved)
		bar.addSubview(status)
		bar.addSubview(slider)

		layout.itemSize = itemSize()
		layout.minimumInteritemSpacing = 8
		layout.minimumLineSpacing = 8
		layout.sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
		grid.collectionViewLayout = layout
		grid.dataSource = self
		grid.delegate = self
		grid.isSelectable = true
		grid.allowsMultipleSelection = false
		grid.backgroundColors = [.textBackgroundColor]
		grid.register(ThumbItem.self, forItemWithIdentifier: ThumbItem.id)
		grid.onClickItem = { [weak self] i in self?.open(at: i) }
		let gridScroll = NSScrollView(frame: NSRect(x: 0, y: 30, width: 940, height: 770))
		gridScroll.autoresizingMask = [.width, .height]
		gridScroll.documentView = grid
		gridScroll.hasVerticalScroller = true
		gridScroll.autohidesScrollers = true
		right.addSubview(gridScroll)
		right.addSubview(bar)

		split.addArrangedSubview(left)
		split.addArrangedSubview(right)
		split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
		window.contentView = split
		if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames SmotrelkaSplit") == nil {
			split.setPosition(260, ofDividerAt: 0)
		}

		outline.nextKeyView = grid
		grid.nextKeyView = outline
	}

	private func itemSize() -> NSSize { NSSize(width: thumbSide, height: thumbSide + 22) }

	private func buildRoots() {
		let home = FileManager.default.homeDirectoryForCurrentUser
		let homeIcon = NSImage(systemSymbolName: "house", accessibilityDescription: nil) ?? FolderNode.folderIcon
		var r = [FolderNode(url: home, icon: homeIcon)]
		let vols = FileManager.default.mountedVolumeURLs(
			includingResourceValuesForKeys: [.volumeNameKey], options: [.skipHiddenVolumes]) ?? []
		for v in vols {
			let icon = NSWorkspace.shared.icon(forFile: v.path)
			r.append(FolderNode(url: v, icon: icon))
		}
		roots = r
		outline.reloadData()
	}

	// MARK: Навигация

	/// Открыть папку: раскрыть её в дереве, показать миниатюры, выделить файл.
	func navigate(to folder: URL, select: URL?) {
		revealInTree(folder)
		showFolder(folder, select: select)
		window.makeFirstResponder(grid)
	}

	private func resolved(_ url: URL) -> String {
		url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
	}

	private func revealInTree(_ folder: URL) {
		let target = resolved(folder)
		var best: (FolderNode, String)?
		for r in roots {
			let rp = resolved(r.url)
			let matches = rp == "/" || target == rp || target.hasPrefix(rp + "/")
			if matches, best == nil || rp.count > best!.1.count { best = (r, rp) }
		}
		guard let (root, rp) = best else { return }
		let rest = target == rp ? "" : String(target.dropFirst(rp == "/" ? 1 : rp.count + 1))
		var node = root
		for comp in rest.split(separator: "/") where !comp.isEmpty {
			let child = node.child(named: String(comp))
			outline.reloadItem(node, reloadChildren: true)
			outline.expandItem(node)
			node = child
		}
		let row = outline.row(forItem: node)
		guard row >= 0 else { return }
		suppressSelection = true
		outline.selectRowIndexes([row], byExtendingSelection: false)
		suppressSelection = false
		outline.scrollRowToVisible(row)
	}

	private func showFolder(_ url: URL, select: URL?) {
		Log.write("folder \(url.path)")
		folder = url
		UserDefaults.standard.set(url.path, forKey: "lastFolder")
		window.title = FileManager.default.displayName(atPath: url.path)
		window.representedURL = url
		files = ImageTypes.imagesIn(folder: url)
		grid.reloadData()
		updateStatus()
		watch(url)
		if let s = select, let i = ImageTypes.index(of: s, in: files) {
			reveal(index: i)
		} else {
			grid.scroll(.zero)
			if !files.isEmpty { grid.selectionIndexPaths = [IndexPath(item: 0, section: 0)] }
		}
	}

	private func updateStatus() {
		let path = (folder?.path ?? "").replacingOccurrences(
			of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~", options: .anchored)
		status.stringValue = "\(path) — \(files.count) \(BrowserController.plural(files.count))"
	}

	static func plural(_ n: Int) -> String {
		let m10 = n % 10, m100 = n % 100
		if m10 == 1 && m100 != 11 { return "изображение" }
		if (2...4).contains(m10) && !(12...14).contains(m100) { return "изображения" }
		return "изображений"
	}

	/// Выделить файл после возврата из просмотра.
	func reveal(_ url: URL?) {
		guard let url, let i = ImageTypes.index(of: url, in: files) else { return }
		reveal(index: i)
	}

	private func reveal(index i: Int) {
		let ip = IndexPath(item: i, section: 0)
		grid.selectionIndexPaths = [ip]
		grid.scrollToItems(at: [ip], scrollPosition: .centeredVertically)
		window.makeFirstResponder(grid)
	}

	func show() {
		window.makeKeyAndOrderFront(nil)
		NSApp.activate(ignoringOtherApps: true)
	}

	private func open(at i: Int) {
		guard files.indices.contains(i) else { return }
		onOpen?(files, i)
	}

	/// Для debugScript: щелчок мышью по первой миниатюре.
	func debugClickFirst() {
		guard !files.isEmpty, let f = grid.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame else { return }
		let p = grid.convert(NSPoint(x: f.midX, y: f.midY), to: nil)
		for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
			if let e = NSEvent.mouseEvent(
				with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
				windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
			{
				NSApp.postEvent(e, atStart: false)
			}
		}
	}

	// MARK: Клавиатура

	func handleKey(_ e: NSEvent) -> Bool {
		if e.modifierFlags.contains(.command) { return false }
		let gridFocused = window.firstResponder === grid
		switch e.keyCode {
		case 53:  // Esc
			NSApp.terminate(nil)
			return true
		case 36, 76, 49:  // Return, Enter, пробел
			guard gridFocused, let i = grid.selectionIndexPaths.first?.item else { return false }
			open(at: i)
			return true
		case 51, 117:  // ⌫, Delete
			guard gridFocused, let i = grid.selectionIndexPaths.first?.item else { return false }
			trash(at: i)
			return true
		default:
			return false
		}
	}

	private func trash(at i: Int) {
		let url = files[i]
		do {
			try FileManager.default.trashItem(at: url, resultingItemURL: nil)
		} catch {
			NSSound.beep()
			status.stringValue = "Не удалось удалить: \(error.localizedDescription)"
			return
		}
		fileRemoved(url)
	}

	/// Файл удалён (здесь или в просмотрщике).
	func fileRemoved(_ url: URL) {
		guard let i = ImageTypes.index(of: url, in: files) else { return }
		Thumbnailer.shared.forget(url)
		files.remove(at: i)
		grid.deleteItems(at: [IndexPath(item: i, section: 0)])
		updateStatus()
		if !files.isEmpty {
			let n = min(i, files.count - 1)
			grid.selectionIndexPaths = [IndexPath(item: n, section: 0)]
			grid.scrollToItems(at: [IndexPath(item: n, section: 0)], scrollPosition: .nearestHorizontalEdge)
		}
	}

	// MARK: Размер миниатюр

	@objc private func sliderMoved() { setThumbSide(CGFloat(slider.doubleValue)) }

	@objc func biggerThumbs() { setThumbSide(min(thumbSide + 40, 400)) }
	@objc func smallerThumbs() { setThumbSide(max(thumbSide - 40, 80)) }

	private func setThumbSide(_ s: CGFloat) {
		let oldBucket = Thumbnailer.bucket(for: thumbSide)
		thumbSide = s.rounded()
		slider.doubleValue = Double(thumbSide)
		layout.itemSize = itemSize()
		layout.invalidateLayout()
		if Thumbnailer.bucket(for: thumbSide) != oldBucket {
			grid.reloadItems(at: grid.indexPathsForVisibleItems())
		}
	}

	// MARK: Слежение за папкой

	private func watch(_ url: URL) {
		watcher?.cancel()
		watcher = nil
		let fd = Darwin.open(url.path, O_EVTONLY)
		guard fd >= 0 else { return }
		let src = DispatchSource.makeFileSystemObjectSource(
			fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
		src.setEventHandler { [weak self] in self?.scheduleRescan() }
		src.setCancelHandler { Darwin.close(fd) }
		src.resume()
		watcher = src
	}

	private func scheduleRescan() {
		rescanWork?.cancel()
		let work = DispatchWorkItem { [weak self] in self?.rescan() }
		rescanWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
	}

	private func rescan() {
		guard let folder else { return }
		let fresh = ImageTypes.imagesIn(folder: folder)
		guard fresh.map(ImageTypes.key) != files.map(ImageTypes.key) else { return }
		let selected = grid.selectionIndexPaths.first.map { files[$0.item] }
		files = fresh
		grid.reloadData()
		updateStatus()
		if let s = selected, let i = ImageTypes.index(of: s, in: files) {
			grid.selectionIndexPaths = [IndexPath(item: i, section: 0)]
		}
	}

	// MARK: NSOutlineView

	func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
		guard let n = item as? FolderNode else { return roots.count }
		return n.loadChildren().count
	}

	func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
		guard let n = item as? FolderNode else { return roots[index] }
		return n.loadChildren()[index]
	}

	func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
		!((item as? FolderNode)?.isLoadedAndEmpty ?? true)
	}

	func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
		guard let n = item as? FolderNode else { return nil }
		let id = NSUserInterfaceItemIdentifier("folder")
		let cell: NSTableCellView
		if let c = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
			cell = c
		} else {
			cell = NSTableCellView()
			cell.identifier = id
			let iv = NSImageView()
			let tf = NSTextField(labelWithString: "")
			tf.lineBreakMode = .byTruncatingTail
			iv.translatesAutoresizingMaskIntoConstraints = false
			tf.translatesAutoresizingMaskIntoConstraints = false
			cell.addSubview(iv)
			cell.addSubview(tf)
			cell.imageView = iv
			cell.textField = tf
			NSLayoutConstraint.activate([
				iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
				iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
				iv.widthAnchor.constraint(equalToConstant: 16),
				iv.heightAnchor.constraint(equalToConstant: 16),
				tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
				tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
				tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
			])
		}
		cell.textField?.stringValue = n.name
		cell.imageView?.image = n.icon
		return cell
	}

	func outlineViewItemDidExpand(_ notification: Notification) {
		// Пустая папка — убираем треугольник.
		if let n = notification.userInfo?["NSObject"] as? FolderNode, n.isLoadedAndEmpty {
			outline.reloadItem(n)
		}
	}

	func outlineViewSelectionDidChange(_ notification: Notification) {
		guard !suppressSelection, outline.selectedRow >= 0,
			let n = outline.item(atRow: outline.selectedRow) as? FolderNode
		else { return }
		showFolder(n.url, select: nil)
	}

	// MARK: NSCollectionView

	func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
		files.count
	}

	func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath)
		-> NSCollectionViewItem
	{
		let item = collectionView.makeItem(withIdentifier: ThumbItem.id, for: indexPath) as! ThumbItem
		let url = files[indexPath.item]
		item.url = url
		item.cell.label.stringValue = url.lastPathComponent
		item.cell.toolTip = url.lastPathComponent
		if let img = Thumbnailer.shared.cached(url, side: thumbSide) {
			item.cell.imageView.image = img
		} else {
			item.cell.imageView.image = nil
			item.request = Thumbnailer.shared.load(url, side: thumbSide, scale: window.backingScaleFactor) {
				[weak item] img in
				guard let item, item.url == url else { return }
				item.cell.imageView.image = img
				item.request = nil
			}
		}
		return item
	}

	// MARK: NSWindowDelegate

	func windowWillClose(_ notification: Notification) {
		watcher?.cancel()
		onClose?()
	}
}
