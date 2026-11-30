import AppKit

/// Отладка: `defaults write local.slava.smotrelka debugLog -bool true` — журнал в ~/Library/Logs/SimpleSmotrelka.log;
/// `defaults write local.slava.smotrelka debugScript "right,right,up,esc"` — программа сама «нажмёт» клавиши.
enum Log {
	static let enabled = UserDefaults.standard.bool(forKey: "debugLog")
	static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SimpleSmotrelka.log")

	static func write(_ s: @autoclosure () -> String) {
		guard enabled else { return }
		let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(s())\n"
		if let h = try? FileHandle(forWritingTo: url) {
			h.seekToEndOfFile()
			h.write(line.data(using: .utf8)!)
			try? h.close()
		} else {
			try? line.write(to: url, atomically: false, encoding: .utf8)
		}
	}
}

enum DebugScript {
	static let codes: [String: UInt16] = [
		"esc": 53, "right": 124, "left": 123, "up": 126, "down": 125, "zero": 29, "t": 17, "enter": 36,
	]

	static func runIfConfigured() {
		guard let script = UserDefaults.standard.string(forKey: "debugScript"), !script.isEmpty else { return }
		var delay = 1.0
		for name in script.split(separator: ",").map(String.init) {
			DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
				if name == "click" {
					Log.write("debug click")
					(NSApp.delegate as? AppDelegate)?.browser?.debugClickFirst()
					return
				}
				guard let code = codes[name],
					let e = NSEvent.keyEvent(
						with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
						windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "",
						isARepeat: false, keyCode: code)
				else { return }
				Log.write("debug key \(name) → keyWindow=\(NSApp.keyWindow?.title ?? "nil")")
				NSApp.postEvent(e, atStart: false)
			}
			delay += 0.6
		}
	}
}
