import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let width = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:width,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x:CGFloat(width)/1024,y:CGFloat(width)/1024)
        let tile = NSBezierPath(roundedRect:NSRect(x:86,y:86,width:852,height:852),xRadius:192,yRadius:192)
        let light = NSColor(srgbRed:0.16,green:0.79,blue:0.73,alpha:1)
        let dark = NSColor(srgbRed:0.015,green:0.28,blue:0.37,alpha:1)
        NSGradient(starting:light,ending:dark)?.draw(in:tile,angle:-64)
        ctx.translateBy(x:512,y:512)
        for _ in 0..<5 {
            let blade = NSBezierPath()
            blade.move(to:NSPoint(x:-38,y:98))
            blade.curve(to:NSPoint(x:86,y:328), controlPoint1:NSPoint(x:-85,y:272), controlPoint2:NSPoint(x:0,y:350))
            blade.curve(to:NSPoint(x:192,y:187),controlPoint1:NSPoint(x:150,y:311),controlPoint2:NSPoint(x:205,y:250))
            blade.curve(to:NSPoint(x:48,y:88),controlPoint1:NSPoint(x:184,y:118),controlPoint2:NSPoint(x:86,y:193))
            blade.close()
            NSGradient(starting:.white,ending:NSColor(srgbRed:0.68,green:1,blue:0.94,alpha:1))?.draw(in:blade,angle:90)
            ctx.rotate(by:2 * .pi/5)
        }
        NSColor.white.setFill()
        NSBezierPath(ovalIn:NSRect(x:-77,y:-77,width:154,height:154)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
