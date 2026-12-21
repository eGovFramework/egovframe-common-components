import AppKit
let folder = "AppIcon.iconset"
for n in [16,32,128,256,512] {
 for k in [1,2] {
 let s = n*k
 let bmp = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:s,pixelsHigh:s,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
 NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bmp)
 let g = NSGraphicsContext.current!.cgContext
 g.scaleBy(x:CGFloat(s)/1024,y:CGFloat(s)/1024)
 g.addPath(CGPath(roundedRect:CGRect(x:100,y:100,width:824,height:824),cornerWidth:186,cornerHeight:186,transform:nil))
 g.clip()
 g.drawLinearGradient(CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:[CGColor(red:0.02,green:0.15,blue:0.26,alpha:1),CGColor(red:0.04,green:0.65,blue:0.6,alpha:1)] as CFArray,locations:[0,1])!,start:CGPoint(x:300,y:100),end:CGPoint(x:650,y:924),options:[])
 g.setLineWidth(83);g.setLineJoin(.round);g.setLineCap(.round);g.setStrokeColor(CGColor(gray:1,alpha:1))
 g.addLines(between:[CGPoint(x:277,y:330),CGPoint(x:277,y:687),CGPoint(x:512,y:455),CGPoint(x:747,y:687),CGPoint(x:747,y:330)]);g.strokePath()
 g.setFillColor(CGColor(red:0.52,green:1,blue:0.86,alpha:1));g.fillEllipse(in:CGRect(x:463,y:268,width:98,height:98))
 try bmp.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"\(folder)/icon_\(n)x\(n)\(k==2 ? "@2x":"").png"))
 }
}
