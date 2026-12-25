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
        func rim(_ path:CGPath,_ width:CGFloat) {
            guard !tiny else { return }
            let bounds = path.boundingBox
            clipped(path.copy(strokingWithWidth:width,lineCap:.round,lineJoin:.round,miterLimit:1)) {
                linear(P(x:bounds.minX,y:bounds.minY),P(x:bounds.maxX,y:bounds.maxY),
                       [color(0xffffff,0.98),color(0xe4faff,0.65),color(0xdef4ff,0.12),
                        color(0xffffff,0.23),color(0xbdfaff,0.92)])
            }
        }
        linear(P(x:420,y:100),P(x:630,y:930),[color(0x85dfff),color(0x246ff2),color(0x192675)])
        glow(230,210,520,0xe3ffff,0.64)
        glow(880,680,520,0x895bff,0.8)
        glow(307,901,410,0x20bdff,0.65)
        if !tiny {
            clipped(CGPath(ellipseIn:CGRect(x:-300,y:-490,width:1440,height:990),transform:nil)) {
                linear(P(x:450,y:110),P(x:590,y:510),[color(0xffffff,0),color(0xd1faff,0.21)])
            }
            for x in [CGFloat(350),674] {
                clipped(rounded(x-174,786,348,86,43)) {
                    g.saveGState()
                    g.translateBy(x:x,y:827); g.scaleBy(x:1,y:0.23)
                    glow(0,0,170,0x071047,0.74)
                    g.restoreGState()
                }
            }
        }

        // The bottom of the terminal sits behind the front edge of the bench.
        let bezel = tiny ? rounded(210,172,604,422,74) : rounded(238,192,548,388,76)
        if !tiny {
            g.saveGState()
            g.setShadow(offset:CGSize(width:0,height:-14*scale),blur:28*scale,color:color(0x062256,0.62))
            fill(bezel,color(0x102754)); g.restoreGState()
            stroke(bezel,color(0x132b6a,0.38),8)
        }
        clipped(bezel) {
            linear(P(x:345,y:185),P(x:602,y:580),[color(0xffffff,0.88),color(0xbbe0ff,0.42),color(0x5a8bff,0.53)])
        }
        rim(bezel,5)
        let screen = tiny ? rounded(237,202,550,369,55) : rounded(252,206,520,363,63)
        clipped(screen) {
            linear(P(x:335,y:200),P(x:676,y:550),[color(0x172e52,0.94),color(0x0a183b),color(0x11143b)])
            glow(725,559,265,0x009edb,0.34)
            if !tiny {
                clipped(CGPath(ellipseIn:CGRect(x:92,y:-96,width:824,height:440),transform:nil)) {
                    linear(P(x:375,y:195),P(x:514,y:341),[color(0xe4faff,0.22),color(0xb4d6ff,0.035)])
                }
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
                let brace=rounded(x-82,731,164,22,10)
                fill(brace,color(0xb9ebff,0.58))
                rim(brace,3)
            }
            for side in [CGFloat(1),-1] {
                var tilt = CGAffineTransform(translationX:x,y:590)
                tilt.c = side*0.435
                let path = rounded(-leg/2,0,leg,234,tiny ? 5 : 14).copy(using:&tilt)!
                clipped(path) {
                    linear(P(x:x,y:614),P(x:x,y:824),side>0
                        ? [color(0x612534),color(0xd86338),color(0xffac60)]
                        : [color(0xb74a27),color(0xffaf49),color(0xffda89)])
                    let edge = P(x:x-leg/2,y:590)
                    linear(edge,P(x:edge.x+50,y:590-side*22),
                           [color(0xfff8c7,0.52),color(0xffe4ab,0),color(0x973818,0.25)])
                }
                rim(path,3)
            }
        }
        let plank = rounded(162,552,700,84,29)
        if !tiny {
            g.saveGState()
            g.setShadow(offset:CGSize(width:0,height:-11*scale),blur:16*scale,color:color(0x361138,0.55))
            fill(rounded(162,558,700,84,29),color(0x9e461d))
            g.restoreGState()
        }
        enamel(plank,552,636,[0xffedb7,0xffbc69,0xff993e,0xf57c2c])
        clipped(plank) {
            glow(253,550,220,0xfff8ce,0.51)
            if !tiny { fill(rounded(168,556,688,26,13),color(0xfffbe9,0.16)) }
        }
        rim(plank,4)
        let vise = rounded(461,543,102,112,25)
        clipped(vise) {
            linear(P(x:486,y:543),P(x:530,y:658),[color(0x95f4ff),color(0x299aff),color(0x204fc6)])
            glow(558,653,64,0x72faff,0.67)
        }
        rim(vise,4)
        if !tiny {
            let slot = CGMutablePath()
            slot.move(to:P(x:500,y:616));slot.addLine(to:P(x:524,y:580))
            stroke(slot,color(0xb5faff,0.56),23)
            stroke(slot,color(0x113c87),17)
        }
        if !tiny {
            stroke(outline,color(0x122568,0.18),19)
            rim(frame(104),8)
            rim(frame(111),2)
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
