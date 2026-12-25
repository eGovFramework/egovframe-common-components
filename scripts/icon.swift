// MARU WorkBench · a terminal on a trestle bench. Top-left 1024 pt artboard.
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
                linear(P(x:512,y:top),P(x:512,y:bottom),stops.map { color($0) })
                if !tiny { stroke(path,color(0xffffff,0.44),6) }
            }
        }
        func fill(_ path:CGPath,_ c:CGColor) {
            g.addPath(path); g.setFillColor(c); g.fillPath()
        }
        linear(P(x:400,y:100),P(x:590,y:920),[color(0x82caff),color(0x4278ed),color(0x19389a)])
        glow(278,180,510,0xcefffe,0.55)
        glow(804,867,485,0x6540ed,0.55)
        glow(512,790,375,0x07153e,0.75)

        // The bottom of the terminal sits behind the front edge of the bench.
        let bezel = tiny ? rounded(210,172,604,422,74) : rounded(238,192,548,388,76)
        if !tiny {
            g.saveGState()
            g.setShadow(offset:CGSize(width:0,height:-14*scale),blur:28*scale,color:color(0x062256,0.62))
            fill(bezel,color(0x102754)); g.restoreGState()
            stroke(bezel,color(0x152f64),14)
        }
        enamel(bezel,192,580,[0xffffff,0xbddaff,0x8197b9])
        let screen = tiny ? rounded(237,202,550,369,55) : rounded(255,209,514,358,59)
        clipped(screen) {
            linear(P(x:330,y:210),P(x:610,y:550),[color(0x293956),color(0x101a32),color(0x070e22)])
            glow(730,554,260,0x008eb3,0.26)
            if !tiny {
                fill(rounded(255,209,514,60,0),color(0xeaf9ff,0.12))
                for (i,c) in [0xff8075,0xffcd62,0x62e8af].enumerated() {
                    fill(rounded(302+CGFloat(i)*35,230,20,20,10),color(c))
                }
            }
        }
        g.setLineCap(.round)
        let mark = CGMutablePath()
        mark.move(to:P(x:tiny ? 335 : 383,y:tiny ? 277 : 333))
        mark.addLine(to:P(x:tiny ? 463 : 479,y:tiny ? 380 : 408))
        mark.addLine(to:P(x:tiny ? 335 : 383,y:tiny ? 483 : 483))
        stroke(mark,color(0xf6ffff),tiny ? 76 : 52)
        let cursor = CGMutablePath()
        cursor.move(to:P(x:tiny ? 565 : 561,y:483))
        cursor.addLine(to:P(x:tiny ? 689 : 658,y:483))
        glow(610,483,112,0x29ffd6,0.26)
        stroke(cursor,color(0x61ffe3),tiny ? 76 : 50)

        // Two trestles, with darker rear legs and inset steel stretchers.
        let leg:CGFloat = tiny ? 76 : 60
        for x in [CGFloat(350),674] {
            if !tiny {
                enamel(rounded(x-85,732,170,23,7),732,755,[0xcee1fa,0x7789a8])
            }
            for side in [CGFloat(1),-1] {
                let path = CGMutablePath()
                let foot = x+side*102
                path.move(to:P(x:x-leg/2,y:590))
                path.addLine(to:P(x:x+leg/2,y:590))
                path.addLine(to:P(x:foot+leg/2,y:824))
                path.addLine(to:P(x:foot-leg/2,y:824))
                path.closeSubpath()
                if !tiny { stroke(path,color(0x151638,0.6),9) }
                enamel(path,590,824,side>0 ? [0x743121,0xbc632f,0xe58a48] : [0x993c19,0xffab52,0xffcc80])
            }
        }
        let plank = rounded(162,552,700,84,23)
        if !tiny {
            fill(rounded(162,564,700,84,23),color(0x873c1a))
            stroke(plank,color(0x652911,0.6),8)
        }
        enamel(plank,552,636,[0xffdf9c,0xffb45d,0xef853a])
        if !tiny {
            for x in [CGFloat(198),804] {
                fill(rounded(x,582,22,22,11),color(0x914422))
                fill(rounded(x+3,584,16,16,8),color(0xffe2ad))
            }
        }
        let vise = rounded(460,547,104,116,17)
        if !tiny { stroke(vise,color(0x082557,0.85),10) }
        enamel(vise,547,663,[0x83e5ff,0x399bff,0x1555ba])
        if !tiny {
            fill(rounded(490,585,44,44,22),color(0x0c366e))
            fill(rounded(496,588,32,32,16),color(0xc3ecff))
            let slot = CGMutablePath()
            slot.move(to:P(x:504,y:612));slot.addLine(to:P(x:520,y:596))
            stroke(slot,color(0x1a528f),7)
        }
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
