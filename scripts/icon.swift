// MARU WorkBench · W and terminal prompt. Top-left 1024 pt artboard.
// Render each density separately to keep the optical corrections at 16–32 px.
import AppKit

typealias P = CGPoint
let folder = "AppIcon.iconset"
let fm = FileManager.default
let mobile = CommandLine.arguments.dropFirst().first == "--mobile"

func color(_ hex:Int, _ a:CGFloat=1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8)&255)/255,
            blue: CGFloat(hex&255)/255, alpha:a)
}
func icon(_ size:Int, _ file:String) throws {
    let tiny = size <= 32
    let scale = CGFloat(size)/1024
    let bmp = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,
        samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bmp)
    let g = NSGraphicsContext.current!.cgContext
    g.translateBy(x:0,y:CGFloat(size)); g.scaleBy(x:scale,y:-scale)
    func gradient(_ colors:[CGColor]) -> CGGradient {
        CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB)!,colors:colors as CFArray,locations:nil)!
    }
    func linear(_ start:P,_ end:P,_ colors:[CGColor]) {
        g.drawLinearGradient(gradient(colors),start:start,end:end,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }
    func glow(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat,_ hex:Int,_ alpha:CGFloat) {
        let p = P(x:x,y:y)
        g.drawRadialGradient(gradient([color(hex,alpha),color(hex,alpha*0.42),color(hex,0)]),
            startCenter:p,startRadius:0,endCenter:p,endRadius:radius,options:[])
    }
    func frame(_ inset:CGFloat) -> CGPath {
        let path=CGMutablePath(), d=1024-2*inset, r=d*0.337
        func pt(_ u:CGFloat,_ v:CGFloat)->P { P(x:inset+d*u,y:inset+d*v) }
        let f=r/d
        path.move(to:pt(f,0))
        for i in 0..<4 {
            func rot(_ x:CGFloat,_ y:CGFloat)->P {
                switch i {
                case 1: return pt(1-y,x)
                case 2: return pt(1-x,1-y)
                case 3: return pt(y,1-x)
                default: return pt(x,y)
                }
            }
            path.addLine(to:rot(1-f,0))
            path.addCurve(to:rot(1, f),control1:rot(1-0.076*f,0),control2:rot(1,0.076*f))
        }
        path.closeSubpath()
        return path
    }
    func clipped(_ p:CGPath,_ draw:()->Void) {
        g.saveGState(); g.addPath(p); g.clip(); draw(); g.restoreGState()
    }
    func stroke(_ p:CGPath,_ c:CGColor,_ width:CGFloat) {
        g.addPath(p); g.setStrokeColor(c); g.setLineWidth(width);g.setLineJoin(.round);g.strokePath()
    }
    let outline = mobile ? CGPath(rect:CGRect(x:0,y:0,width:1024,height:1024),transform:nil) : frame(tiny ? 76 : 100)
    if !tiny && !mobile {
        g.saveGState()
        g.setShadow(offset:CGSize(width:0,height:-13*scale),blur:22*scale,color:color(0x041325,0.36))
        g.addPath(outline);g.setFillColor(color(0x071529));g.fillPath();g.restoreGState()
    }
    clipped(outline) {
        linear(P(x:340,y:80),P(x:586,y:920),[color(0x363748),color(0x20212e),color(0x12121b)])
        if !tiny {
            glow(157,108,608,0x89869f,0.18)
            if !mobile {
                stroke(outline,color(0x080914,0.42),11)
                stroke(frame(105),color(0xffffff,0.15),5)
            }
        }

        // One continuous W. Its two rounded feet leave space for a terminal prompt.
        let w = CGMutablePath()
        w.move(to:P(x:238,y:312))
        w.addLine(to:P(x:308,y:678))
        w.addCurve(to:P(x:399,y:692),control1:P(x:319,y:736),control2:P(x:376,y:744))
        w.addLine(to:P(x:512,y:478))
        w.addLine(to:P(x:625,y:692))
        w.addCurve(to:P(x:716,y:678),control1:P(x:648,y:744),control2:P(x:705,y:736))
        w.addLine(to:P(x:786,y:312))
        clipped(w.copy(strokingWithWidth:tiny ? 110 : 96,lineCap:.round,lineJoin:.round,miterLimit:1)) {
            linear(P(x:330,y:260),P(x:669,y:762),[color(0xffba60),color(0xff8952),color(0xff6057)])
        }
        g.setLineCap(.round)
        let prompt = CGMutablePath()
        prompt.move(to:P(x:412,y:249))
        prompt.addLine(to:P(x:484,y:308))
        prompt.addLine(to:P(x:412,y:367))
        prompt.move(to:P(x:554,y:367))
        prompt.addLine(to:P(x:623,y:367))
        stroke(prompt,color(0xfffefa),tiny ? 57 : 45)
    }
    try bmp.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
}
if mobile {
    guard CommandLine.arguments.count == 3 else { fatalError("usage: --mobile <resources>") }
    let destination = CommandLine.arguments[2]
    try icon(180,"\(destination)/apple-touch-icon.png")
    for size in [192,512] { try icon(size,"\(destination)/icon-\(size).png") }
} else {
    try fm.createDirectory(atPath:folder,withIntermediateDirectories:true)
    for n in [16,32,128,256,512] {
        for k in [1,2] {
            try icon(n*k,"\(folder)/icon_\(n)x\(n)\(k==2 ? "@2x":"").png")
        }
    }
    try icon(384,"docs/icon.png")
}
