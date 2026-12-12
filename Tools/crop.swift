import AppKit
// 用法: swift crop.swift in.png out.png x y w h
let a = CommandLine.arguments
guard a.count == 7,
      let img = NSImage(contentsOfFile: a[1]),
      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { exit(1) }
let x = Int(a[3])!, y = Int(a[4])!, w = Int(a[5])!, h = Int(a[6])!
guard let cropped = cg.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else { exit(1) }
let rep = NSBitmapImageRep(cgImage: cropped)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
print("cropped \(a[2]) \(w)x\(h)")
