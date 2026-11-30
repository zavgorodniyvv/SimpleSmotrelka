import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Какие файлы считаем картинками и как перечисляем папку.
enum ImageTypes {
	static let extensions: Set<String> = [
		"jpg", "jpeg", "jpe", "jfif", "png", "gif", "heic", "heif", "avif", "jxl", "webp",
		"tif", "tiff", "bmp", "ico", "icns", "psd", "psb", "svg", "jp2", "tga", "exr", "hdr",
		// RAW с камер
		"dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2",
		"pef", "srw", "3fr", "erf", "mrw", "raw", "rwl", "iiq", "dcr", "mos",
	]

	static func isImage(_ url: URL) -> Bool {
		extensions.contains(url.pathExtension.lowercased())
	}

	/// Картинки папки (без вложенных), по имени — как сортирует Finder.
	static func imagesIn(folder: URL) -> [URL] {
		let items = (try? FileManager.default.contentsOfDirectory(
			at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
		return items.filter(isImage).sorted {
			$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
		}
	}

	/// Сравнение путей с учётом разной нормализации Юникода (кириллица/иврит в именах).
	static func key(_ url: URL) -> String {
		url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
	}

	static func same(_ a: URL, _ b: URL) -> Bool { key(a) == key(b) }

	static func index(of url: URL, in list: [URL]) -> Int? {
		let k = key(url)
		return list.firstIndex { key($0) == k }
	}
}

/// Загруженная картинка для просмотрщика.
final class LoadedImage {
	let image: NSImage
	/// Размер оригинала в пикселях (с учётом поворота по EXIF); для SVG — собственный размер в точках.
	let pixelSize: CGSize
	let isVector: Bool
	/// Показан уменьшенный вариант, оригинал надо догрузить.
	let needsFull: Bool

	init(image: NSImage, pixelSize: CGSize, isVector: Bool = false, needsFull: Bool = false) {
		self.image = image
		self.pixelSize = pixelSize
		self.isVector = isVector
		self.needsFull = needsFull
	}
}

enum ImageLoader {
	/// Больше этого GPU-текстура не рисуется — режем.
	static let maxDecodePixels = 16384

	private static func info(_ src: CGImageSource, index: Int) -> CGSize? {
		guard let p = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any],
			let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
			let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0
		else { return nil }
		let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
		return o >= 5 && o <= 8 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
	}

	private static func decode(_ src: CGImageSource, index: Int, maxPixel: Int, fromEmbedded: Bool) -> CGImage? {
		var opts: [CFString: Any] = [
			kCGImageSourceCreateThumbnailWithTransform: true,
			kCGImageSourceThumbnailMaxPixelSize: maxPixel,
			kCGImageSourceShouldCacheImmediately: true,
		]
		if fromEmbedded {
			opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
		} else {
			opts[kCGImageSourceCreateThumbnailFromImageAlways] = true
		}
		return CGImageSourceCreateThumbnailAtIndex(src, index, opts as CFDictionary)
	}

	private static func isRaw(_ src: CGImageSource) -> Bool {
		guard let t = CGImageSourceGetType(src) as String?, let ut = UTType(t) else { return false }
		return ut.conforms(to: .rawImage)
	}

	/// Быстрая загрузка под размер экрана (maxPixel — длинная сторона экрана в пикселях).
	static func loadPreview(_ url: URL, maxPixel: Int) -> LoadedImage? {
		let ext = url.pathExtension.lowercased()
		if ext == "svg" {
			guard let img = NSImage(contentsOf: url), img.size.width > 0, img.size.height > 0 else {
				return quickLook(url, maxPixel: maxPixel)
			}
			return LoadedImage(image: img, pixelSize: img.size, isVector: true)
		}
		guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
			CGImageSourceGetCount(src) > 0
		else { return quickLook(url, maxPixel: maxPixel) }

		let count = CGImageSourceGetCount(src)
		let type = CGImageSourceGetType(src) as String?
		let idx = CGImageSourceGetPrimaryImageIndex(src)
		let size = info(src, index: idx)

		// Анимированный GIF: NSImageView проигрывает его сам.
		if count > 1, type == UTType.gif.identifier, let img = NSImage(contentsOf: url) {
			let s = size ?? img.size
			return LoadedImage(image: img, pixelSize: s)
		}

		let longSide = size.map { Int(max($0.width, $0.height).rounded()) } ?? maxPixel
		let target = min(longSide, maxPixel, maxDecodePixels)
		var cg: CGImage?
		if isRaw(src) {
			// В RAW обычно есть встроенное JPEG-превью почти полного размера — берём его, это мгновенно.
			cg = decode(src, index: idx, maxPixel: target, fromEmbedded: true)
			if let c = cg, max(c.width, c.height) < target / 2 { cg = nil }
		}
		if cg == nil { cg = decode(src, index: idx, maxPixel: target, fromEmbedded: false) }
		if cg == nil { cg = CGImageSourceCreateImageAtIndex(src, idx, nil) }
		guard let image = cg else { return quickLook(url, maxPixel: maxPixel) }

		let full = size ?? CGSize(width: image.width, height: image.height)
		let decodedLong = max(image.width, image.height)
		let needsFull = Int(max(full.width, full.height)) > decodedLong && decodedLong < maxDecodePixels
		return LoadedImage(image: NSImage(cgImage: image, size: .zero), pixelSize: full, needsFull: needsFull)
	}

	/// Полное разрешение (с ограничением по размеру текстуры).
	static func loadFull(_ url: URL) -> CGImage? {
		guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
		else { return nil }
		let idx = CGImageSourceGetPrimaryImageIndex(src)
		let size = info(src, index: idx)
		let longSide = size.map { Int(max($0.width, $0.height).rounded()) } ?? maxDecodePixels
		return decode(src, index: idx, maxPixel: min(longSide, maxDecodePixels), fromEmbedded: false)
	}

	/// Запасной путь для форматов, которые ImageIO не открыл: системный Quick Look.
	static func quickLook(_ url: URL, maxPixel: Int) -> LoadedImage? {
		let side = CGFloat(maxPixel)
		let req = QLThumbnailGenerator.Request(
			fileAt: url, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
		let sem = DispatchSemaphore(value: 0)
		var result: CGImage?
		QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
			result = rep?.cgImage
			sem.signal()
		}
		_ = sem.wait(timeout: .now() + 10)
		guard let cg = result else { return nil }
		return LoadedImage(
			image: NSImage(cgImage: cg, size: .zero), pixelSize: CGSize(width: cg.width, height: cg.height))
	}
}

/// Миниатюры для сетки — через Quick Look (понимает всё, что понимает Finder, и кэширует).
final class Thumbnailer {
	static let shared = Thumbnailer()
	private let cache = NSCache<NSString, NSImage>()

	init() { cache.countLimit = 3000 }

	/// Размер запроса квантуем, чтобы при движении ползунка не перегенерировать всё подряд.
	static func bucket(for side: CGFloat) -> CGFloat {
		side <= 128 ? 128 : side <= 256 ? 256 : 512
	}

	static func cacheKey(_ url: URL, side: CGFloat) -> NSString {
		"\(ImageTypes.key(url))|\(Int(bucket(for: side)))" as NSString
	}

	func cached(_ url: URL, side: CGFloat) -> NSImage? {
		cache.object(forKey: Thumbnailer.cacheKey(url, side: side))
	}

	func forget(_ url: URL) {
		for b: CGFloat in [128, 256, 512] { cache.removeObject(forKey: Thumbnailer.cacheKey(url, side: b)) }
	}

	@discardableResult
	func load(_ url: URL, side: CGFloat, scale: CGFloat, completion: @escaping (NSImage?) -> Void)
		-> QLThumbnailGenerator.Request
	{
		let b = Thumbnailer.bucket(for: side)
		let key = Thumbnailer.cacheKey(url, side: side)
		let req = QLThumbnailGenerator.Request(
			fileAt: url, size: CGSize(width: b, height: b), scale: scale, representationTypes: .all)
		QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
			let img = rep?.nsImage
			DispatchQueue.main.async {
				if let img { self?.cache.setObject(img, forKey: key) }
				completion(img)
			}
		}
		return req
	}

	func cancel(_ req: QLThumbnailGenerator.Request) {
		QLThumbnailGenerator.shared.cancel(req)
	}
}
