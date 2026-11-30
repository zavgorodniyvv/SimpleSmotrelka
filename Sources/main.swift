import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, ViewerDelegate {
	var viewer: ViewerController?
	var browser: BrowserController?
	/// Программа, из которой нас вызвали, — ей вернём фокус при выходе.
	var previousApp: NSRunningApplication?
	private var launchHandled = false
	private var keyMonitor: Any?

	/// Пути из командной строки (запуск из терминала или --snapshot).
	lazy var cliPaths: [URL] = CommandLine.arguments.dropFirst()
		.filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
		.map { URL(fileURLWithPath: $0) }

	func applicationWillFinishLaunching(_ notification: Notification) {
		rememberCaller()
		installMenu()
		keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
			guard let self else { return e }
			Log.write("key \(e.keyCode) viewerKey=\(self.viewer?.window.isKeyWindow ?? false) browserKey=\(self.browser?.window.isKeyWindow ?? false)")
			// Просмотрщик закрывает весь экран: пока он есть, клавиши — ему.
			if let v = self.viewer { return v.handleKey(e) ? nil : e }
			if let b = self.browser, b.window.isKeyWindow || NSApp.keyWindow == nil { return b.handleKey(e) ? nil : e }
			return e
		}
	}

	/// Кто нас вызвал. Надёжнее всего — отправитель события «открыть файл» (Finder при двойном щелчке);
	/// иначе — активная программа (кроме нас и loginwindow).
	private func rememberCaller() {
		if let ev = NSAppleEventManager.shared().currentAppleEvent,
			let pidDesc = ev.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
		{
			let pid = pid_t(pidDesc.int32Value)
			if pid > 0, pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
				app.activationPolicy == .regular
			{
				previousApp = app
				return
			}
		}
		// Владелец самого верхнего обычного окна на экране (frontmostApplication при запуске бывает устаревшим).
		if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
			as? [[String: Any]]
		{
			for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
				guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
					let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular
				else { continue }
				previousApp = app
				return
			}
		}
		if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != getpid(),
			f.bundleIdentifier != "com.apple.loginwindow"
		{
			previousApp = f
		}
	}

	// Двойной щелчок в Finder: файл приходит сюда (до didFinishLaunching при холодном старте).
	func application(_ sender: NSApplication, open urls: [URL]) {
		launchHandled = true
		guard let url = urls.first else { return }
		rememberCaller()
		Log.write("open \(url.lastPathComponent), caller=\(previousApp?.localizedName ?? "nil")")
		openURL(url)
	}

	private func openURL(_ url: URL) {
		var isDir: ObjCBool = false
		FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
		if isDir.boolValue {
			showBrowser(folder: url, select: nil)
		} else {
			openFromFinder(url)
		}
	}

	// Запуск без файла (Dock, Spotlight, Launchpad) — окно с деревом.
	func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

	func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
		guard !launchHandled, cliPaths.isEmpty else { return true }
		launchHandled = true
		showBrowser(folder: nil, select: nil)
		return true
	}

	func applicationDidFinishLaunching(_ notification: Notification) {
		Log.write("launch: front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil") caller=\(previousApp?.localizedName ?? "nil") handled=\(launchHandled) viewer=\(viewer != nil)")
		DebugScript.runIfConfigured()
		if let p = cliPaths.first, !launchHandled {
			launchHandled = true
			openURL(p)
			return
		}
		DispatchQueue.main.async {
			if !self.launchHandled && self.viewer == nil && self.browser == nil {
				self.launchHandled = true
				self.showBrowser(folder: nil, select: nil)
			}
		}
	}

	func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
		if viewer == nil { showBrowser(folder: browser?.folder, select: nil) }
		return false
	}

	func applicationWillTerminate(_ notification: Notification) {
		Log.write("terminate → activate \(previousApp?.localizedName ?? "nil")")
		if let p = previousApp, !p.isTerminated {
			NSApp.yieldActivation(to: p)
			p.activate(from: NSRunningApplication.current, options: [])
		}
	}

	// MARK: Режимы

	private func screenWithMouse() -> NSScreen {
		let p = NSEvent.mouseLocation
		return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
	}

	func openFromFinder(_ url: URL) {
		let folder = url.deletingLastPathComponent()
		var files = ImageTypes.imagesIn(folder: folder)
		if ImageTypes.index(of: url, in: files) == nil {
			// Папка не читается (нет прав) или расширение незнакомое — показываем хотя бы этот файл.
			files.append(url)
			files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
		}
		let idx = ImageTypes.index(of: url, in: files) ?? 0
		openViewer(files: files, index: idx, origin: .finder, screen: screenWithMouse())
	}

	func openViewer(files: [URL], index: Int, origin: ViewerController.Origin, screen: NSScreen) {
		if let v = viewer {
			v.setFiles(files, index: index, origin: origin)
			v.show()
			return
		}
		let v = ViewerController(files: files, index: index, origin: origin, screen: screen)
		v.delegate = self
		v.offscreen = Snapshot.active
		viewer = v
		v.show()
	}

	func showBrowser(folder: URL?, select: URL?) {
		let b: BrowserController
		if let existing = browser {
			b = existing
		} else {
			b = BrowserController()
			b.onOpen = { [weak self, weak b] files, i in
				guard let self, let b else { return }
				self.openViewer(
					files: files, index: i, origin: .browser, screen: b.window.screen ?? self.screenWithMouse())
			}
			b.onClose = { [weak self] in
				guard let self else { return }
				self.browser = nil
				if self.viewer == nil { NSApp.terminate(nil) }
			}
			browser = b
		}
		let target = folder ?? lastFolder()
		b.navigate(to: target, select: select)
		if !Snapshot.active { b.show() }
	}

	private func lastFolder() -> URL {
		if let p = UserDefaults.standard.string(forKey: "lastFolder") {
			var isDir: ObjCBool = false
			if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
				return URL(fileURLWithPath: p, isDirectory: true)
			}
		}
		let pics = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
		return FileManager.default.fileExists(atPath: pics.path) ? pics : FileManager.default.homeDirectoryForCurrentUser
	}

	// MARK: ViewerDelegate

	func viewerWantsClose(_ v: ViewerController) {
		Log.write("viewer close, origin=\(v.origin)")
		let last = v.currentURL
		switch v.origin {
		case .browser:
			v.close()
			viewer = nil
			if let b = browser {
				b.reveal(last)
				b.show()
			} else {
				NSApp.terminate(nil)
			}
		case .finder:
			if let b = browser, b.window.isVisible {
				// Окно с деревом открыто — его не убиваем, просто отдаём фокус обратно.
				v.close()
				viewer = nil
				if let p = previousApp, !p.isTerminated {
					NSApp.yieldActivation(to: p)
					p.activate(from: NSRunningApplication.current, options: [])
				} else {
					NSApp.hide(nil)
				}
			} else {
				v.window.orderOut(nil)
				NSApp.terminate(nil)
			}
		}
	}

	func viewerWantsBrowser(_ v: ViewerController) {
		let url = v.currentURL
		v.origin = .browser
		showBrowser(folder: url?.deletingLastPathComponent(), select: url)
		v.close()
		viewer = nil
		browser?.show()
	}

	func viewer(_ v: ViewerController, didTrash url: URL) {
		browser?.fileRemoved(url)
	}

	// MARK: Меню

	@objc func biggerThumbs() { browser?.biggerThumbs() }
	@objc func smallerThumbs() { browser?.smallerThumbs() }

	private func installMenu() {
		let main = NSMenu()
		let appItem = NSMenuItem()
		let appMenu = NSMenu()
		appMenu.addItem(withTitle: "О программе SimpleSmotrelka", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
		appMenu.addItem(.separator())
		appMenu.addItem(withTitle: "Скрыть SimpleSmotrelka", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
		appMenu.addItem(withTitle: "Завершить SimpleSmotrelka", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
		appItem.submenu = appMenu
		main.addItem(appItem)

		let viewItem = NSMenuItem()
		let viewMenu = NSMenu(title: "Вид")
		viewMenu.addItem(withTitle: "Крупнее миниатюры", action: #selector(biggerThumbs), keyEquivalent: "=")
		viewMenu.addItem(withTitle: "Мельче миниатюры", action: #selector(smallerThumbs), keyEquivalent: "-")
		viewItem.submenu = viewMenu
		main.addItem(viewItem)

		let winItem = NSMenuItem()
		let winMenu = NSMenu(title: "Окно")
		winMenu.addItem(withTitle: "Закрыть", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
		winMenu.addItem(withTitle: "Свернуть", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
		winItem.submenu = winMenu
		main.addItem(winItem)
		NSApp.mainMenu = main
		NSApp.windowsMenu = winMenu
	}
}

// MARK: - Служебные режимы

enum Snapshot {
	static var active = false

	/// --snapshot <файл|папка> <out.png>: рисует окно просмотра или браузера в PNG, не показывая его.
	static func schedule(out: String, delegate: AppDelegate) {
		DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
			var data: Data?
			if let v = delegate.viewer {
				data = v.snapshotPNG()
			} else if let b = delegate.browser, let cv = b.window.contentView {
				b.window.layoutIfNeeded()
				// Выделение в стиле source list рисуется материалом окна, без экрана — чёрная плашка.
				func tables(in v: NSView) -> [NSTableView] {
					(v as? NSTableView).map { [$0] } ?? v.subviews.flatMap { tables(in: $0) }
				}
				for t in tables(in: cv) where t.style == .sourceList {
					t.style = .inset
					t.backgroundColor = .clear
				}
				cv.layoutSubtreeIfNeeded()
				if let rep = cv.bitmapImageRepForCachingDisplay(in: cv.bounds),
					let out = cv.bitmapImageRepForCachingDisplay(in: cv.bounds)
				{
					cv.cacheDisplay(in: cv.bounds, to: rep)
					// Фон окна в contentView не входит: без подложки прозрачные места выходят чёрными.
					NSGraphicsContext.saveGraphicsState()
					NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
					cv.effectiveAppearance.performAsCurrentDrawingAppearance {
						NSColor.windowBackgroundColor.setFill()
						NSRect(origin: .zero, size: out.size).fill()
					}
					rep.draw(in: NSRect(origin: .zero, size: out.size),
						from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
					NSGraphicsContext.restoreGraphicsState()
					data = out.representation(using: .png, properties: [:])
				}
			}
			if let data { try? data.write(to: URL(fileURLWithPath: out)) }
			print(data == nil ? "snapshot failed" : "snapshot: \(out)")
			exit(data == nil ? 1 : 0)
		}
	}
}

enum Registration {
	static func types() -> [UTType] {
		var seen = Set<String>()
		return ImageTypes.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
			.filter { !$0.isDynamic && seen.insert($0.identifier).inserted }
	}

	/// Настройки LaunchServices «тип файла → программа». Системный вызов смены программы на этой macOS
	/// ждёт подтверждения в окне на каждый тип, поэтому пишем записи сами и перезапускаем lsd.
	static let lsDomain = "com.apple.LaunchServices/com.apple.launchservices.secure" as CFString
	static let myID = "local.slava.smotrelka"

	private static func handlers() -> [[String: Any]] {
		(CFPreferencesCopyAppValue("LSHandlers" as CFString, lsDomain) as? [[String: Any]]) ?? []
	}

	private static func save(_ h: [[String: Any]]) {
		CFPreferencesSetAppValue("LSHandlers" as CFString, h as CFArray, lsDomain)
		CFPreferencesAppSynchronize(lsDomain)
		let p = Process()
		p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
		p.arguments = ["lsd"]
		try? p.run()
		p.waitUntilExit()
		Thread.sleep(forTimeInterval: 2)
	}

	private static func report(_ ids: [String]) {
		for id in ids {
			let now = UTType(id).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0)?.lastPathComponent } ?? "—"
			print(id.padding(toLength: 34, withPad: " ", startingAt: 0), now)
		}
	}

	/// Сделать SimpleSmotrelka программой по умолчанию для всех форматов (или только для перечисленных UTI).
	static func register(only: [String]) {
		if Bundle.main.bundleURL.pathExtension == "app" { LSRegisterURL(Bundle.main.bundleURL as CFURL, true) }
		let ids = only.isEmpty ? types().map(\.identifier) : only
		let lower = Set(ids.map { $0.lowercased() })
		var h = handlers().filter { !lower.contains((($0["LSHandlerContentType"] as? String) ?? "").lowercased()) }
		let now = Int(Date().timeIntervalSinceReferenceDate)
		for id in ids {
			h.append([
				"LSHandlerContentType": id,
				"LSHandlerRoleAll": myID,
				"LSHandlerPreferredVersions": ["LSHandlerRoleAll": "-"],
				"LSHandlerModificationDate": now,
			])
		}
		save(h)
		report(ids)
	}

	/// Убрать наши записи — вернутся прежние программы (Просмотр и т.п.).
	static func unregister() {
		let mine = handlers().compactMap { ($0["LSHandlerRoleAll"] as? String) == myID ? $0["LSHandlerContentType"] as? String : nil }
		save(handlers().filter { ($0["LSHandlerRoleAll"] as? String) != myID })
		report(mine)
	}
}

enum SelfTest {
	static func run(_ path: String) {
		let url = URL(fileURLWithPath: path)
		var isDir: ObjCBool = false
		FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
		let files = isDir.boolValue ? ImageTypes.imagesIn(folder: url) : [url]
		print("файлов: \(files.count)")
		for f in files {
			let t0 = Date()
			let p = ImageLoader.loadPreview(f, maxPixel: 3456)
			let t1 = Date()
			var fullInfo = ""
			if p?.needsFull == true {
				let cg = ImageLoader.loadFull(f)
				fullInfo = cg.map { " full \($0.width)x\($0.height) \(Int(Date().timeIntervalSince(t1) * 1000))ms" } ?? " full FAILED"
			}
			if let p {
				let rep = p.image.representations.first
				print(String(format: "%-40@ orig %5.0fx%-5.0f preview %5dx%-5d %4dms%@%@", f.lastPathComponent,
					p.pixelSize.width, p.pixelSize.height, rep?.pixelsWide ?? 0, rep?.pixelsHigh ?? 0,
					Int(t1.timeIntervalSince(t0) * 1000), p.isVector ? " vector" : (p.image.representations.first as? NSBitmapImageRep)?.value(forProperty: .frameCount).map { " animated \($0) frames" } ?? "", fullInfo))
			} else {
				print("\(f.lastPathComponent): НЕ ОТКРЫЛСЯ")
			}
		}
	}
}

// MARK: - Точка входа

let args = CommandLine.arguments
if args.count >= 2 {
	switch args[1] {
	case "--register":
		Registration.register(only: Array(args.dropFirst(2)))
		exit(0)
	case "--unregister":
		Registration.unregister()
		exit(0)
	case "--selftest":
		SelfTest.run(args.count > 2 ? args[2] : ".")
		exit(0)
	default:
		break
	}
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
if args.count >= 4, args[1] == "--snapshot" {
	Snapshot.active = true
	Snapshot.schedule(out: args[3], delegate: delegate)
}
app.run()
