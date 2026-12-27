import AppKit
let out=URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
for side in [16,32,128,256,512] {
    for scale in 1...2 {
        let px=side*scale
        let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:px,pixelsHigh:px,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
        let ctx=NSGraphicsContext.current!.cgContext
        ctx.scaleBy(x:CGFloat(px)/1024,y:CGFloat(px)/1024)
        let rect=NSRect(x:92,y:92,width:840,height:840)
        let tile=NSBezierPath(roundedRect:rect,xRadius:196,yRadius:196)
        ctx.saveGState()
        ctx.setShadow(offset:CGSize(width:0,height:-14),blur:23,color:NSColor.black.withAlphaComponent(0.26).cgColor)
        NSColor.systemBlue.setFill()
        tile.fill()
        ctx.restoreGState()
        NSGradient(colors:[NSColor(red:0.14,green:0.72,blue:1,alpha:1),NSColor(red:0.05,green:0.35,blue:0.89,alpha:1),NSColor(red:0.13,green:0.14,blue:0.67,alpha:1)])!.draw(in:tile,angle:240)
        let center=NSPoint(x:512,y:512)
        let loop=NSBezierPath()
        loop.appendArc(withCenter:center,radius:260,startAngle:124,endAngle:434,clockwise:false)
        loop.lineCapStyle = .round
        loop.lineWidth=79
        NSColor.white.setStroke()
        loop.stroke()
        let head=NSBezierPath()
        head.move(to:NSPoint(x:568,y:884))
        head.line(to:NSPoint(x:512,y:758))
        head.line(to:NSPoint(x:628,y:671))
        head.lineWidth=72
        head.lineCapStyle = .round
        head.lineJoinStyle = .round
        head.stroke()
        let check=NSBezierPath()
        check.move(to:NSPoint(x:394,y:504))
        check.line(to:NSPoint(x:479,y:418))
        check.line(to:NSPoint(x:648,y:596))
        check.lineWidth=71
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        NSColor(red:0.53,green:1,blue:0.85,alpha:1).setStroke()
        check.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let file="icon_\(side)x\(side)"+(scale==2 ? "@2x":"")+".png"
        try rep.representation(using:.png,properties:[:])!.write(to:out.appendingPathComponent(file))
    }
}
