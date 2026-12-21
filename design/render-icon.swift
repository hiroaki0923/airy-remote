// design/ の SVG から、アプリのアイコン（1024×1024 の PNG、アルファなし）を作る。ふつうの版、暗い外観用、色合い用の 3 つ。
// 使い方（リポジトリのルートで）: swift design/render-icon.swift
import AppKit

let folder = "AiryRemote/Assets.xcassets/AppIcon.appiconset"
// 元の絵と、作る画像。どれも端まで塗ってあり、アルファは付けない
let icons = [
    ("design/AppIcon.svg", "AppIcon.png"),
    ("design/AppIcon-Dark.svg", "AppIcon-Dark.png"),
    ("design/AppIcon-Tinted.svg", "AppIcon-Tinted.png"),
]
let side = 1024

for (svg, png) in icons {
    guard let image = NSImage(contentsOf: URL(fileURLWithPath: svg)) else { fatalError("SVG を読めない: \(svg)") }
    guard let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { fatalError("描く先を作れない") }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.current = nil
    guard let rendered = context.makeImage(),
          let data = NSBitmapImageRep(cgImage: rendered).representation(using: .png, properties: [:])
    else { fatalError("PNG にできない: \(svg)") }
    let output = URL(fileURLWithPath: "\(folder)/\(png)")
    try data.write(to: output)
    print("書いた: \(output.path)")
}
