import AppKit

protocol ViewerDelegate: AnyObject {
	func viewerWantsClose(_ viewer: ViewerController)
	func viewerWantsBrowser(_ viewer: ViewerController)
	func viewer(_ viewer: ViewerController, didTrash url: URL)
}

/// Окно без рамки на весь экран: без этого переопределения оно не получает клавиатуру.
final class ViewerWindow: NSWindow {
	override var canBecomeKey: Bool { true }
	override var canBecomeMain: Bool { true }
}

/// Держит картинку по центру, когда она меньше экрана.
final class CenteringClipView: NSClipView {
	override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
		var r = super.constrainBoundsRect(proposedBounds)
		guard let doc = documentView else { return r }
		let f = doc.frame
		if r.width > f.width { r.origin.x = (f.width - r.width) / 2 }
		if r.height > f.height { r.origin.y = (f.height - r.height) / 2 }
		return r
	}
}

/// Колесо мыши — масштаб у курсора; трекпад — прокрутка, щипок — масштаб (штатно).
final class ZoomScrollView: NSScrollView {
	var onWheelZoom: ((CGFloat, NSPoint) -> Void)?
	var onMagnify: (() -> Void)?

	override func scrollWheel(with event: NSEvent) {
		if event.hasPreciseScrollingDeltas {
			super.scrollWheel(with: event)
			return
		}
		let dy = event.scrollingDeltaY
		guard dy != 0, let doc = documentView else { return }
		onWheelZoom?(dy > 0 ? 1.15 : 1 / 1.15, doc.convert(event.locationInWindow, from: nil))
	}

	override func magnify(with event: NSEvent) {
		super.magnify(with: event)
		onMagnify?()
	}

	override func smartMagnify(with event: NSEvent) {
		super.smartMagnify(with: event)
		onMagnify?()
	}
}

/// Картинка, которую можно таскать мышью.
final class PanImageView: NSImageView {
	override func mouseDown(with event: NSEvent) {
		NSCursor.closedHand.push()
	}

	override func mouseDragged(with event: NSEvent) {
		guard let clip = superview as? NSClipView, let sv = enclosingScrollView else { return }
		let m = sv.magnification
		var o = clip.bounds.origin
		o.x -= event.deltaX / m
		o.y += event.deltaY / m
		let r = clip.constrainBoundsRect(NSRect(origin: o, size: clip.bounds.size))
		clip.scroll(to: r.origin)
		sv.reflectScrolledClipView(clip)
	}

	override func mouseUp(with event: NSEvent) {
		NSCursor.pop()
	}
}

/// Полупрозрачная подпись внизу экрана, гаснет сама.
final class OverlayView: NSView {
	private let label = NSTextField(labelWithString: "")
	private var hideWork: DispatchWorkItem?

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
		layer?.cornerRadius = 10
		label.font = .systemFont(ofSize: 15, weight: .medium)
		label.textColor = .white
		label.lineBreakMode = .byTruncatingMiddle
		label.alignment = .center
		addSubview(label)
		alphaValue = 0
	}

	required init?(coder: NSCoder) { fatalError() }

	func show(_ text: String, seconds: Double = 2.5) {
		label.stringValue = text
		label.sizeToFit()
		guard let sv = superview else { return }
		let maxW = sv.bounds.width - 80
		let w = min(label.frame.width + 32, maxW)
		let h = label.frame.height + 14
		frame = NSRect(x: (sv.bounds.width - w) / 2, y: 40, width: w, height: h).integral
		label.frame = NSRect(x: 16, y: 7, width: w - 32, height: label.frame.height)
		hideWork?.cancel()
		NSAnimationContext.runAnimationGroup { $0.duration = 0.1; animator().alphaValue = 1 }
		let work = DispatchWorkItem { [weak self] in
			NSAnimationContext.runAnimationGroup { $0.duration = 0.5; self?.animator().alphaValue = 0 }
		}
		hideWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
	}
}

final class ViewerController: NSObject {
	enum Origin { case finder, browser }

	let window: ViewerWindow
	var origin: Origin
	weak var delegate: ViewerDelegate?
	private(set) var files: [URL]
	private(set) var index: Int

	private let scrollView = ZoomScrollView()
	private let imageView = PanImageView()
	private let overlay = OverlayView()
	private var current: LoadedImage?
	private var token = 0
	private let previewCache = NSCache<NSURL, LoadedImage>()
	private let loadQueue = OperationQueue()
	private let prefetchQueue = OperationQueue()
	private let fullQueue = OperationQueue()
	private let maxPreviewPixel: Int
	/// Без показа на экране — для --snapshot.
	var offscreen = false

	var currentURL: URL? { files.indices.contains(index) ? files[index] : nil }

	init(files: [URL], index: Int, origin: Origin, screen: NSScreen) {
		self.files = files
		self.index = index
		self.origin = origin
		let frame = screen.frame
		window = ViewerWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
		maxPreviewPixel = Int(max(frame.width, frame.height) * screen.backingScaleFactor)
		super.init()

		previewCache.countLimit = 6
		loadQueue.maxConcurrentOperationCount = 2
		prefetchQueue.maxConcurrentOperationCount = 2
		prefetchQueue.qualityOfService = .utility
		fullQueue.maxConcurrentOperationCount = 1

		window.setFrame(frame, display: false)
		window.backgroundColor = .black
		window.isOpaque = true
		window.hasShadow = false
		window.isReleasedWhenClosed = false
		window.title = "SimpleSmotrelka"
		window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]

		let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
		content.wantsLayer = true
		content.layer?.backgroundColor = NSColor.black.cgColor

		let clip = CenteringClipView()
		clip.drawsBackground = true
		clip.backgroundColor = .black
		scrollView.contentView = clip
		scrollView.frame = content.bounds
		scrollView.autoresizingMask = [.width, .height]
		scrollView.drawsBackground = true
		scrollView.backgroundColor = .black
		scrollView.hasHorizontalScroller = false
		scrollView.hasVerticalScroller = false
		scrollView.allowsMagnification = true
		scrollView.usesPredominantAxisScrolling = false
		imageView.imageScaling = .scaleAxesIndependently
		imageView.imageFrameStyle = .none
		imageView.animates = true
		imageView.isEditable = false
		scrollView.documentView = imageView
		scrollView.onWheelZoom = { [weak self] f, p in self?.zoom(by: f, at: p) }
		scrollView.onMagnify = { [weak self] in self?.showZoomLevel() }

		content.addSubview(scrollView)
		content.addSubview(overlay)
		window.contentView = content
	}

	// MARK: - Показ и закрытие

	func show() {
		guard !offscreen else { showCurrent(); return }
		NSApp.presentationOptions = [.hideDock, .hideMenuBar]
		window.makeKeyAndOrderFront(nil)
		NSApp.activate(ignoringOtherApps: true)
		NSCursor.setHiddenUntilMouseMoves(true)
		showCurrent()
	}

	func close() {
		loadQueue.cancelAllOperations()
		prefetchQueue.cancelAllOperations()
		fullQueue.cancelAllOperations()
		window.orderOut(nil)
		NSApp.presentationOptions = []
		window.close()
	}

	func setFiles(_ files: [URL], index: Int, origin: Origin) {
		self.files = files
		self.index = index
		self.origin = origin
		showCurrent()
	}

	// MARK: - Клавиатура

	/// true — клавиша обработана.
	func handleKey(_ e: NSEvent) -> Bool {
		if e.modifierFlags.contains(.command) { return false }
		switch e.keyCode {
		case 53: delegate?.viewerWantsClose(self)  // Esc
		case 124: step(+1)  // →
		case 123: step(-1)  // ←
		case 126: zoom(by: 1.25, at: nil)  // ↑
		case 125: zoom(by: 1 / 1.25, at: nil)  // ↓
		case 29, 82: fitToScreen(animated: true)  // 0
		case 18, 83: actualSize()  // 1
		case 51, 117: trashCurrent()  // ⌫, Delete
		case 17: delegate?.viewerWantsBrowser(self)  // T
		default: break  // остальное глотаем, чтобы не было системного «бума»
		}
		return true
	}

	private func step(_ d: Int) {
		NSCursor.setHiddenUntilMouseMoves(true)
		let n = index + d
		guard files.indices.contains(n) else {
			overlay.show(d > 0 ? "Последний файл в папке" : "Первый файл в папке", seconds: 1.5)
			return
		}
		index = n
		showCurrent()
	}

	// MARK: - Загрузка

	private func label(for url: URL) -> String {
		"\(url.lastPathComponent)    \(index + 1) / \(files.count)"
	}

	func showCurrent() {
		guard let url = currentURL else { return }
		Log.write("show \(index + 1)/\(files.count) \(url.lastPathComponent)")
		token += 1
		let t = token
		overlay.show(label(for: url))
		loadQueue.cancelAllOperations()
		prefetchQueue.cancelAllOperations()
		fullQueue.cancelAllOperations()

		if let cached = previewCache.object(forKey: url as NSURL) {
			present(cached, url: url, token: t)
		} else {
			let maxPx = maxPreviewPixel
			let op = BlockOperation()
			op.addExecutionBlock { [weak self, weak op] in
				guard op?.isCancelled == false else { return }
				let li = ImageLoader.loadPreview(url, maxPixel: maxPx)
				DispatchQueue.main.async {
					guard let self else { return }
					if let li { self.previewCache.setObject(li, forKey: url as NSURL) }
					guard t == self.token else { return }
					if let li {
						self.present(li, url: url, token: t)
					} else {
						self.current = nil
						self.imageView.image = nil
						self.overlay.show("Не удалось открыть: \(url.lastPathComponent)", seconds: 4)
					}
				}
			}
			loadQueue.addOperation(op)
		}
		prefetch(index + 1)
		prefetch(index - 1)
	}

	private func prefetch(_ i: Int) {
		guard files.indices.contains(i) else { return }
		let url = files[i]
		guard previewCache.object(forKey: url as NSURL) == nil else { return }
		let maxPx = maxPreviewPixel
		let op = BlockOperation()
		op.addExecutionBlock { [weak self, weak op] in
			guard op?.isCancelled == false, let li = ImageLoader.loadPreview(url, maxPixel: maxPx) else { return }
			DispatchQueue.main.async { self?.previewCache.setObject(li, forKey: url as NSURL) }
		}
		prefetchQueue.addOperation(op)
	}

	private func pointSize(_ li: LoadedImage) -> CGSize {
		if li.isVector { return li.pixelSize }
		let s = window.backingScaleFactor
		return CGSize(width: li.pixelSize.width / s, height: li.pixelSize.height / s)
	}

	private func present(_ li: LoadedImage, url: URL, token t: Int) {
		current = li
		let size = pointSize(li)
		li.image.size = size
		imageView.image = li.image
		imageView.frame = NSRect(origin: .zero, size: size)
		fitToScreen(animated: false)

		guard li.needsFull else { return }
		let op = BlockOperation()
		op.addExecutionBlock { [weak self, weak op] in
			guard op?.isCancelled == false, let cg = ImageLoader.loadFull(url) else { return }
			DispatchQueue.main.async {
				guard let self, t == self.token, self.current === li else { return }
				self.imageView.image = NSImage(cgImage: cg, size: size)
			}
		}
		fullQueue.addOperation(op)
	}

	// MARK: - Масштаб

	private func fitMagnification() -> CGFloat {
		let vis = scrollView.bounds.size
		let doc = imageView.frame.size
		guard doc.width > 0, doc.height > 0 else { return 1 }
		var m = min(vis.width / doc.width, vis.height / doc.height)
		if current?.isVector != true { m = min(m, 1) }  // мелкие картинки не растягиваем
		return m
	}

	private func updateLimits() {
		let fit = fitMagnification()
		scrollView.minMagnification = min(fit, 1) * 0.25
		scrollView.maxMagnification = max(32, fit * 4)
	}

	func fitToScreen(animated: Bool) {
		updateLimits()
		let m = fitMagnification()
		let center = NSPoint(x: imageView.frame.midX, y: imageView.frame.midY)
		if animated {
			NSAnimationContext.runAnimationGroup { ctx in
				ctx.duration = 0.15
				scrollView.animator().setMagnification(m, centeredAt: center)
			}
		} else {
			scrollView.setMagnification(m, centeredAt: center)
		}
		if animated { showZoomLevel(m) }
	}

	private func actualSize() {
		guard current != nil else { return }
		let clip = scrollView.contentView
		scrollView.setMagnification(1, centeredAt: NSPoint(x: clip.bounds.midX, y: clip.bounds.midY))
		showZoomLevel()
	}

	func zoom(by factor: CGFloat, at docPoint: NSPoint?) {
		guard current != nil else { return }
		updateLimits()
		let clip = scrollView.contentView
		var p = docPoint ?? NSPoint(x: clip.bounds.midX, y: clip.bounds.midY)
		let old = scrollView.magnification
		var m = old * factor
		// Залипаем на «по экрану» и 100%, когда проезжаем их.
		for snap in [fitMagnification(), 1] where (old < snap && m > snap) || (old > snap && m < snap) {
			m = snap
			break
		}
		m = min(max(m, scrollView.minMagnification), scrollView.maxMagnification)
		if abs(m - fitMagnification()) < 0.0001 { p = NSPoint(x: imageView.frame.midX, y: imageView.frame.midY) }
		scrollView.setMagnification(m, centeredAt: p)
		showZoomLevel()
	}

	private func showZoomLevel(_ value: CGFloat? = nil) {
		let mag = value ?? scrollView.magnification
		let pct = Int((mag * 100).rounded())
		Log.write("zoom \(pct)%")
		let fit = abs(mag - fitMagnification()) < 0.0001
		overlay.show(fit ? "\(pct)% — по размеру экрана" : "\(pct)%", seconds: 1.2)
	}

	// MARK: - Удаление

	private func trashCurrent() {
		guard let url = currentURL else { return }
		do {
			try FileManager.default.trashItem(at: url, resultingItemURL: nil)
		} catch {
			overlay.show("Не удалось удалить: \(error.localizedDescription)", seconds: 4)
			return
		}
		previewCache.removeObject(forKey: url as NSURL)
		files.remove(at: index)
		delegate?.viewer(self, didTrash: url)
		if files.isEmpty {
			delegate?.viewerWantsClose(self)
			return
		}
		index = min(index, files.count - 1)
		showCurrent()
		overlay.show("В Корзине: \(url.lastPathComponent)    \(label(for: files[index]))", seconds: 2.5)
	}

	// MARK: - Для --snapshot

	func snapshotPNG() -> Data? {
		guard let v = window.contentView else { return nil }
		v.layoutSubtreeIfNeeded()
		guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
		v.cacheDisplay(in: v.bounds, to: rep)
		return rep.representation(using: .png, properties: [:])
	}
}
