import Foundation
import CoreGraphics

// Only geometric patterns. No saved screenshots, labels or game art.
@main
enum PanelLayoutTests {
    static func main() {
        var failures = [String]()
        var count = 0
        func picture(_ height: Int, _ bg: Double = 0.64) -> CGContext {
            let c = CGContext(data: nil, width: 900, height: height, bitsPerComponent: 8, bytesPerRow: 3600,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.translateBy(x: 0, y: Double(height))
            c.scaleBy(x: 1, y: -1)
            c.setFillColor(gray: bg, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 900, height: height))
            return c
        }
        func check(_ c: CGContext, _ expected: MenuCue?, _ label: String) {
            let image = c.makeImage()!
            let cue = MenuDetector.classify(DetectorFixtures.surface(image), proactive: true)!
            let allowed = expected.map { $0 == cue } ?? (cue == .uncertain || cue == .play)
            if !allowed || cue != MenuDetector.classify(image, interaction: true) {
                failures.append("\(label) 得到 \(cue)")
            }
            count += 1
        }
        // Five columns with a visible wing as in the keyboard E panel.
        // The same tiles floating in a scene without a panel boundary
        // must not be classified as a menu.
        for (h,title) in [(584,22),(562,0),(506,0),(675,24),(450,15)] {
            let unit = Double(h-title)
            let delta = unit * 0.088
            for panel in [true,false] {
                for alpha in [0.74,1.0] {
                    for scroll in [0.0,0.4,0.8] {
                        let c = picture(h)
                        c.setFillColor(red: 1, green: 0.82, blue: 0.07, alpha: 1)
                        c.fill(CGRect(x: 439,y: h/12,width: 22,height: 7))
                        if panel {
                            c.setFillColor(gray: 0.28, alpha: 1)
                            c.fill(CGRect(x: 900-0.542*unit, y: 0, width: unit, height: Double(h)))
                        }
                        for row in 0..<7 {
                            for col in 0..<5 {
                                let x = 900 - unit*0.122 - delta*Double(col)
                                let y = unit*0.32 + (Double(row)+scroll)*delta
                                let box = CGRect(x: x-delta*0.43, y: y-delta*0.43, width: delta*0.86, height: delta*0.86)
                                c.setFillColor(gray: 0.09, alpha: 1)
                                c.addPath(CGPath(roundedRect: box, cornerWidth: 9, cornerHeight: 9, transform: nil))
                                c.fillPath()
                                c.setFillColor(gray: 0.98, alpha: alpha)
                                c.fillEllipse(in: box.insetBy(dx: delta*0.23, dy: delta*0.16))
                            }
                        }
                        check(c, panel ? .actions : nil, "动作格 \(h) \(alpha) \(scroll) 边界 \(panel)")
                    }
                }
            }
        }
        for h in [416, 506, 584] {
            for side in [1,5] {
                for alpha in [0.25,0.6] {
                    for filled in [true,false] {
                        let c = picture(h,0.19)
                        let radius = Double(h)*0.041
                        let circle = CGRect(x: Double(side)*150-radius, y: Double(h)*0.757-radius,
                                            width: radius*2, height: radius*2)
                        c.setLineWidth(max(2,Double(h)/165))
                        c.setStrokeColor(gray: 1, alpha: alpha)
                        c.setFillColor(gray: 1, alpha: alpha)
                        if filled { c.fillEllipse(in: circle) } else { c.strokeEllipse(in: circle) }
                        check(c, filled ? .uncertain : .play, "触控圆环 \(h) \(side) \(alpha) 实心 \(filled)")
                    }
                }
            }
            for rows in 0...2 {
                let c = picture(h, 0.72)
                for row in 0..<rows {
                    for i in 0..<(10-row) {
                        let x = (0.095 + Double(i)*0.081 + Double(row)*0.0405)*900
                        let y = (0.56 + Double(row)*0.10)*Double(h)
                        c.setFillColor(gray: 0.99, alpha: 1)
                        c.fill(CGRect(x: x+4, y: y, width: 65, height: 0.076*Double(h)))
                    }
                }
                check(c,rows == 2 ? .chat : .uncertain,"旧式键盘 \(h) 行 \(rows)")
            }
        }
        // Classic confirmation controls are wider apart and higher up.
        // Green highlights and two crosses must not stand in for X and ✓.
        for h in [416, 506, 584, 675] {
            for halfGap in [0.16,0.18,0.195] {
                for shape in 0...3 {
                    let c = picture(h, 0.6)
                    let gap = (Double(h)*halfGap).rounded()
                    let arm = (gap*0.142).rounded()
                    let y = (0.522*Double(h)).rounded()
                    for side in [-1.0,1.0] {
                        c.saveGState()
                        c.translateBy(x: 450 + side*gap, y: y)
                        if shape != 3 {
                            c.setFillColor(gray: 0.17, alpha: 1)
                            c.fill(CGRect(x: -gap*0.42, y: -gap*0.42, width: gap*0.84, height: gap*0.84))
                        }
                        c.setLineWidth(arm*0.37)
                        c.setLineCap(.round)
                        c.setLineJoin(.round)
                        if shape == 1 {
                            c.setStrokeColor(red: 0.70, green: 1, blue: 0.51, alpha: 1)
                        } else {
                            c.setStrokeColor(red: 0.97, green: 0.94, blue: 0.87, alpha: 1)
                        }
                        if side < 0 || shape == 2 {
                            c.move(to: CGPoint(x: -arm, y: -arm))
                            c.addLine(to: CGPoint(x: arm, y: arm))
                            c.move(to: CGPoint(x: -arm, y: arm))
                            c.addLine(to: CGPoint(x: arm, y: -arm))
                        } else {
                            c.move(to: CGPoint(x: -arm*1.09, y: 0))
                            c.addLine(to: CGPoint(x: -arm*0.18, y: arm))
                            c.addLine(to: CGPoint(x: arm, y: -arm))
                        }
                        c.strokePath()
                        c.restoreGState()
                    }
                    check(c,shape == 0 ? .dialog : nil,"旧确认框 \(h) \(halfGap) \(shape)")
                }
            }
        }
        // The golden HUD returns while an old confirm box is still fading.
        // Neither a column nor a vertically cropped edge alone can prolong
        // a closed menu when the HUD underneath is present.
        for h in [416,506,584] {
            for intensity in [0.05,0.25,0.46] {
                for kind in 0...3 {
                    let c = picture(h,0.71)
                    c.setFillColor(red: 1,green: 0.82,blue: 0.07,alpha: 1)
                    c.fill(CGRect(x:439,y:h/12,width:22,height:7))
                    c.setFillColor(gray: 0.71-intensity,alpha: 1)
                    let height = Double(h)
                    if kind <= 1 {
                        let half = Double(h)*0.38
                        c.fill(CGRect(x:450-half,y:height*0.24,width:2*half,
                                      height:height*(kind == 0 ? 0.53 : 0.21)))
                    } else {
                        c.fill(CGRect(x:583,y:0,width:317,height:height))
                        if kind == 3 {
                            c.setFillColor(gray:1,alpha:1)
                            for y in [0.2,0.42] {
                                c.fillEllipse(in:CGRect(x:730,y:height*y,width:12,height:12))
                            }
                        }
                    }
                    check(c, (kind == 0 || kind == 3) ? .uncertain : .play,
                          "淡出弹层和树干 \(h) \(intensity) \(kind)")
                }
            }
        }
        // The single-column touch layout keeps four or five equally
        // spaced icons on a shaded strip. Rows or a boundary alone are
        // insufficient, even at very high scene brightness.
        for h in [350,408,416,450] {
            let height = Double(h), width = 900.0
            for side in [true,false] {
                for marks in 0...5 {
                    let c = picture(h,side ? 0.91 : 0.57)
                    if side {
                        c.setFillColor(gray:0.57,alpha:1)
                        c.fill(CGRect(x:585,y:0,width:315,height:height))
                    }
                    for i in 0..<marks {
                        let x = width*0.795
                        let y = height * (0.5+Double(i-2)*0.182)
                        c.setFillColor(gray:0.19,alpha:1)
                        c.fill(CGRect(x:x-height*0.055,y:y-height*0.055,width:height*0.11,height:height*0.11))
                        c.setFillColor(gray:1,alpha:1)
                        c.fillEllipse(in:CGRect(x:x-height*0.019,y:y-height*0.029,width:height*0.038,height:height*0.058))
                    }
                    check(c, side && marks >= 4 ? .friends : nil, "单列面板 \(h) \(marks) \(side)")
                }
            }
        }
        // A floating X or a pair of highlights on a wall cannot by itself
        // release a cursor. Include genuine legacy X + help geometry.
        for h in [350,408,416,450,506] {
            let height = Double(h)
            for mask in 0..<8 {
                let c = picture(h,mask & 1 == 1 ? 0.72 : 0.12)
                if mask & 1 == 1 {
                    c.setFillColor(gray:0.12,alpha:1)
                    c.fill(CGRect(x:585,y:0,width:315,height:height))
                }
                let centre = 833.0, y = (height*0.04).rounded(), r = (height*0.0104).rounded()
                c.setLineCap(.round)
                c.setLineWidth(max(2.4,r*0.58))
                c.setStrokeColor(gray:0.98,alpha:1)
                if mask & 2 == 2 {
                    for k in [-1.0,1.0] {
                        c.move(to:CGPoint(x:centre-r,y:y-k*r))
                        c.addLine(to:CGPoint(x:centre+r,y:y+k*r))
                    }
                    c.strokePath()
                }
                if mask & 4 == 4 {
                    let x = centre-(height*0.075).rounded()
                    c.move(to:CGPoint(x:x-r*0.75,y:y-r*0.75))
                    c.addLine(to:CGPoint(x:x,y:y-r*1.25))
                    c.addLine(to:CGPoint(x:x+r*0.75,y:y-r*0.7))
                    c.addLine(to:CGPoint(x:x,y:y+r*0.2))
                    c.strokePath()
                    c.setFillColor(gray:0.98,alpha:1)
                    c.fillEllipse(in:CGRect(x:x-1.7,y:y+r*1.25-1.7,width:3.4,height:3.4))
                }
                check(c,mask == 7 ? .friends : nil,"右上控制 \(h) 掩码 \(mask)")
            }
        }
        // A partial-height scene cut can have opposite diagonals and two
        // bright foreground shapes. Only the real layered drawer has the
        // darker backdrop above AND below the action icons.
        for h in [416, 506, 584, 675] {
            let height = Double(h), width = height*0.60, edge = 900-width
            for slope in [0.15,0.29] {
                for mask in 0..<4 {
                    for light in [0.58,0.82] {
                        let c = picture(h,light)
                        for section in 0...1 {
                            let shaded = mask & (1 << section) != 0
                            c.setFillColor(gray: shaded ? light * 0.23 : light * 0.80, alpha: 1)
                            c.fill(CGRect(x:edge,y:Double(section)*height/2,width:width,height:height/2))
                        }
                        c.setStrokeColor(gray:1,alpha:1)
                        c.setLineWidth(max(1.8, height*0.004))
                        c.setFillColor(gray:1,alpha:1)
                        for (i,sign) in [-1.0,1.0].enumerated() {
                            let y = height*(0.21 + Double(i)*0.34)
                            let x = edge + width*0.11
                            c.move(to:CGPoint(x:x, y:y))
                            c.addLine(to:CGPoint(x:x+height*0.13*slope*sign, y:y+height*0.13))
                            c.strokePath()
                            c.fillEllipse(in:CGRect(x:edge+width*0.43,y:y,width:height*0.035,height:height*0.035))
                        }
                        check(c,mask == 3 ? .friends : nil,"分层背景 \(h) \(mask) \(slope) \(light)")
                    }
                }
            }
        }
        // Bright lattice windows at the shrine in the Dawn footage.
        for rotation in -10...10 {
            for gap in [10.0,13.0,16.0,21.0] {
                let c = picture(416,0.38)
                c.translateBy(x: 774, y: 110)
                c.rotate(by: Double(rotation)*Double.pi/180)
                c.setFillColor(gray: 0.98, alpha: 1)
                for i in -8...8 {
                    for j in -12...12 {
                        let x = gap*Double(i), y = gap*Double(j)
                        c.fillEllipse(in: CGRect(x: x, y: y, width: gap*0.75, height: gap*0.75))
                    }
                }
                check(c,nil,"窗格 \(rotation) \(gap)")
            }
        }
        print("动作格、窗口边界、摇杆、屏幕键盘、旧式弹窗与场景干扰 \(count) 项，异常 \(failures.count)")
        if failures.count > 0 {
            for issue in failures.prefix(10) { print(issue) }
            exit(1)
        }
    }
}
