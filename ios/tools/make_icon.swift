// Regenerates the iPhone app icon: the Mac icon's bars (app/tools/make_icon.swift) on a full-bleed square, since iOS cuts the corners itself.
// Run from ios/: swift tools/make_icon.swift
import AppKit

let bars: [CGRect] = [
    CGRect(x: 19, y: 36, width: 8, height: 24), CGRect(x: 32, y: 20, width: 8, height: 56),
    CGRect(x: 45, y: 32, width: 8, height: 32), CGRect(x: 58, y: 25, width: 8, height: 46),
    CGRect(x: 71, y: 37, width: 6, height: 22),
]
let px = 1024
// No alpha channel: App Store Connect rejects icons that have one.
let cg = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
cg.setFillColor(CGColor(srgbRed: 77 / 255, green: 111 / 255, blue: 240 / 255, alpha: 1))
cg.fill(CGRect(x: 0, y: 0, width: px, height: px))
// The Mac icon's body is 824 of 1024; keep the bars about the same size against the visible shape.
let unit = CGFloat(px) * 0.86 / 96
cg.translateBy(x: 0, y: CGFloat(px)); cg.scaleBy(x: 1, y: -1)
cg.translateBy(x: (CGFloat(px) - 96 * unit) / 2, y: (CGFloat(px) - 96 * unit) / 2)
cg.scaleBy(x: unit, y: unit)
cg.setFillColor(CGColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x14 / 255, alpha: 1))
bars.forEach { cg.fill($0) }
let out = URL(fileURLWithPath: "Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, cg.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest), "could not write the icon")
