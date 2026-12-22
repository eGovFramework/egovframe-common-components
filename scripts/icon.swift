// MARU WorkBench · a terminal in a tool case. Top-left 1024 pt artboard.
// Render each density separately to keep the optical corrections at 16–32 px.
import AppKit

typealias P = CGPoint
let folder = "AppIcon.iconset"
let fm = FileManager.default
try fm.createDirectory(atPath:folder,withIntermediateDirectories:true)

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
    let outline = frame(tiny ? 76 : 100)
    if !tiny {
        g.saveGState()
        g.setShadow(offset:CGSize(width:0,height:-13*scale),blur:22*scale,color:color(0x041325,0.36))
        g.addPath(outline);g.setFillColor(color(0x071529));g.fillPath();g.restoreGState()
    }
    clipped(outline) {
        func rounded(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat) -> CGPath {
            CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:r,cornerHeight:r,transform:nil)
        }
        func enamel(_ path:CGPath,_ top:CGFloat,_ bottom:CGFloat,_ stops:[Int]) {
            clipped(path) {
                linear(P(x:485,y:top),P(x:539,y:bottom),stops.map { color($0) })
                if !tiny { stroke(path,color(0xffffff,0.44),6) }
            }
        }
        linear(P(x:300,y:110),P(x:715,y:915),[color(0x283f80),color(0x141d48),color(0x080e26)])
        glow(172,110,620,0x5f95ff,0.65)
        glow(820,845,435,0x165bb4,0.55)
        let handle = rounded(355,217,314,208,70)
        g.saveGState()
        if !tiny { g.setShadow(offset:CGSize(width:0,height:-15*scale),blur:26*scale,color:color(0x040a28,0.7)) }
        stroke(handle,color(0x0f768d),tiny ? 82 : 64)
        g.restoreGState()
        let grip = rounded(355,209,314,208,70)
        stroke(grip,color(0x83fff0),tiny ? 68 : 51)
        if !tiny { stroke(rounded(355,189,314,208,70),color(0xe2fffa,0.8),6) }

        let shell = rounded(181,315,662,475,102)
        if !tiny {
            g.saveGState()
            g.setShadow(offset:CGSize(width:0,height:-28*scale),blur:31*scale,color:color(0x01051b,0.8))
            g.addPath(shell); g.setFillColor(color(0x065686)); g.fillPath()
            g.restoreGState()
            enamel(rounded(181,344,662,465,102),344,809,[0x108fba,0x055382])
        }
        enamel(shell,315,790,[0xaffff5,0x38ded1,0x0ab5bc,0x088cae])
        let screen = tiny ? rounded(220,375,584,346,72) : rounded(223,397,578,344,64)
        if !tiny {
            stroke(screen,color(0xc7ffff,0.5),9)
            stroke(rounded(223,392,578,344,64),color(0x067b92),8)
        }
        clipped(screen) {
            linear(P(x:350,y:380),P(x:650,y:740),[color(0x182854),color(0x0b1634),color(0x18234a)])
            glow(788,754,289,0x266fb2,0.45)
        }
        if !tiny {
            for x in [CGFloat(273),315,357] {
                g.setFillColor(color(0x074d68,0.85))
                g.fillEllipse(in:CGRect(x:x-11,y:347,width:22,height:22))
            }
            stroke(rounded(666,351,82,12,6),color(0xf0ffff,0.95),5)
        }
        g.setLineCap(.round)
        let mark = CGMutablePath()
        mark.move(to:P(x:tiny ? 323 : 353,y:tiny ? 452 : 476))
        mark.addLine(to:P(x:tiny ? 444 : 467,y:tiny ? 549 : 569))
        mark.addLine(to:P(x:tiny ? 323 : 353,y:tiny ? 646 : 662))
        stroke(mark,color(0xf3ffff),tiny ? 76 : 58)
        let cursor = CGMutablePath()
        let baseline:CGFloat = tiny ? 646 : 662
        cursor.move(to:P(x:tiny ? 549 : 566,y:baseline))
        cursor.addLine(to:P(x:tiny ? 697 : 684,y:baseline))
        glow(627,baseline,110,0xffb34a,0.24)
        stroke(cursor,color(0xffcd68),tiny ? 76 : 58)
        if !tiny {
            stroke(outline,color(0x020e23,0.23),16)
            stroke(frame(103),color(0xc9f5ff,0.38),4)
        }
    }
    try bmp.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
}
for n in [16,32,128,256,512] {
    for k in [1,2] {
        try icon(n*k,"\(folder)/icon_\(n)x\(n)\(k==2 ? "@2x":"").png")
    }
}
try icon(384,"docs/icon.png")
