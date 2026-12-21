// MARU · 월하능선. All coordinates use a top-left 1024 pt artboard.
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
        linear(P(x:470,y:110),P(x:560,y:680),[color(0x08132f),color(0x10365c),color(0x217d97)])
        glow(235,95,460,0x438bd0,0.38)
        glow(594,418,340,0x4ebdc2,0.48)
        let mx:CGFloat=550, my:CGFloat=tiny ? 315 : 310, radius:CGFloat=tiny ? 104 : 78
        glow(mx,my,245,0xffd69c,0.26)
        glow(mx,my,radius*1.55,0xffce83,0.4)
        let moon=CGPath(ellipseIn:CGRect(x:mx-radius,y:my-radius,width:2*radius,height:2*radius),transform:nil)
        clipped(moon) {
            linear(P(x:mx-20,y:my-radius),P(x:mx+20,y:my+radius),[color(0xfffef0),color(0xffedc1),color(0xffbc74)])
        }
        if !tiny { stroke(moon,color(0xfff9de,0.68),2.5) }
        // Rolled glass edges, each ridge cut from a separate continuous Bezier curve.
        func ridge(_ start:CGFloat, _ curves:[[CGFloat]], _ colors:[Int], _ a:P, _ b:P,
                   _ rim:Int, _ shine:P) {
            let line=CGMutablePath()
            line.move(to:P(x:0,y:start))
            for c in curves {
                line.addCurve(to:P(x:c[4],y:c[5]),control1:P(x:c[0],y:c[1]),control2:P(x:c[2],y:c[3]))
            }
            let plane=line.mutableCopy()!
            plane.addLine(to:P(x:1024,y:1100));plane.addLine(to:P(x:0,y:1100));plane.closeSubpath()
            if !tiny {
                g.saveGState()
                g.setShadow(offset:CGSize(width:0,height:6*scale),blur:26*scale,color:color(0x001332,0.36))
                g.addPath(plane); g.setFillColor(color(colors.last!)); g.fillPath();g.restoreGState()
            }
            clipped(plane) {
                linear(a,b,colors.map{color($0)})
                glow(shine.x,shine.y,207,rim,0.55)
                if !tiny {
                    stroke(line,color(rim,0.12),28)
                    stroke(line,color(rim,0.23),13)
                    stroke(line,color(0xffffff,0.60),4)
                }
            }
        }
        ridge(615, [[252,570,283,289,381,347],[489,410,544,622,1024,615]],
              [0xb0fff1,0x39ccd1,0x1678af,0x0e316e],P(x:305,y:337),P(x:511,y:687),0xd5fff7,P(x:363,y:321))
        ridge(753, [[305,745,484,564,666,424],[750,359,771,518,1024,584]],
              [0xc0fff0,0x39d6ae,0x0b908f,0x074370],P(x:666,y:420),P(x:835,y:696),0xedfff1,P(x:702,y:402))
        ridge(450, [[254,477,352,577,480,627],[651,693,751,729,1024,726]],
              [0x96fcf0,0x25bcca,0x1267a8,0x0a3677],P(x:154,y:466),P(x:308,y:869),0xbafffa,P(x:184,y:465))
        ridge(806, [[269,793,444,680,612,610],[741,556,865,537,1024,520]],
              [0x71ebcc,0x15adaf,0x116b99,0x112f65],P(x:769,y:541),P(x:839,y:934),0xa9ffeb,P(x:765,y:530))
        ridge(572, [[235,590,350,667,503,664],[709,661,838,554,1024,665]],
              [0x134a6b,0x0a284c,0x06152e],P(x:495,y:610),P(x:515,y:927),0x4787a6,P(x:90,y:606))
        // The prompt sits below the ridgeline, clear of the reflected light.
        let mark=CGMutablePath()
        mark.move(to:P(x:tiny ? 363 : 406,y:tiny ? 706 : 716))
        mark.addLine(to:P(x:tiny ? 452 : 471,y:tiny ? 777 : 769))
        mark.addLine(to:P(x:tiny ? 363 : 406,y:tiny ? 848 : 822))
        let cursor=CGMutablePath()
        cursor.move(to:P(x:tiny ? 535 : 534,y:tiny ? 844 : 821))
        cursor.addLine(to:P(x:tiny ? 660 : 627,y:tiny ? 844 : 821))
        g.setLineCap(.round)
        stroke(mark,color(0xf5fffa),tiny ? 54 : 34)
        stroke(cursor,color(0x7af5d2),tiny ? 54 : 34)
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
