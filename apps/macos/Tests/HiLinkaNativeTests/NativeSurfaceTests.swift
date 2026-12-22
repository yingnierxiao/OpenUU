import AppKit
import AVFoundation
import XCTest
import WebKit
@testable import OpenUUDesktop

final class NativeSurfaceTests: XCTestCase {
    @MainActor
    func testGeometryAndInputFollowLetterbox() throws {
        _ = NSApplication.shared
        let sink = RecordingInputSink()
        let renderer = VideoDisplayRenderer()
        let surface = HiLinkaNativeSurface(bridge: sink, renderer: renderer, windowID: 42)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        // 测试窗口由 Swift 持有，关闭时不能再由 AppKit 隐式释放。
        window.isReleasedWhenClosed = false
        let parent = try XCTUnwrap(window.contentView)
        defer { surface.retire(); window.close() }
        surface.syncSize(width: 1920, height: 1080)
        try surface.attach(to: parent, rect: ["x":0.0,"y":0.1,"width":1.0,"height":0.9])
        XCTAssertEqual(surface.frame.minY, 0, accuracy: 0.01)
        XCTAssertEqual(surface.frame.height, 540, accuracy: 0.01)
        XCTAssertEqual(surface.input.frame.width, 960, accuracy: 0.01)
        XCTAssertEqual(surface.input.frame.minX, 20, accuracy: 0.01)
        let location = surface.input.convert(NSPoint(x:480,y:270), to:nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with:.leftMouseDown,location:location,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1))
        surface.input.mouseDown(with: click)
        XCTAssertEqual(sink.mouse.last?.0,42)
        XCTAssertEqual(try XCTUnwrap(sink.mouse.last?.1),480,accuracy:0.01)
        XCTAssertEqual(try XCTUnwrap(sink.mouse.last?.2),270,accuracy:0.01)
        surface.focus(false)
        XCTAssertEqual(sink.mouse.last?.3,2)
        XCTAssertThrowsError(try surface.update(rect:["x":0.0,"y":0.1,"width":1.0,"height":1.0]))
        surface.detach()
        XCTAssertNil(surface.superview)
        try surface.attach(to: parent, rect:["x":0.0,"y":0.0,"width":1.0,"height":1.0])
        surface.retire()
        XCTAssertThrowsError(try surface.attach(to:parent,rect:["x":0.0,"y":0.0,"width":1.0,"height":1.0]))
    }

    @MainActor
    func testWebToolbarAndNativeVideoHaveSeparateHitAreas() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let parent = try XCTUnwrap(window.contentView)
        let webview = WKWebView(frame:parent.bounds)
        parent.addSubview(webview)
        let surface = HiLinkaNativeSurface(bridge:RecordingInputSink(),renderer:VideoDisplayRenderer(),windowID:9)
        defer { surface.retire(); window.close() }
        surface.syncSize(width:1600,height:1080)
        try surface.attach(to:parent,rect:["x":0.0,"y":0.1,"width":1.0,"height":0.9])
        let toolbarHit = try XCTUnwrap(parent.hitTest(NSPoint(x:400,y:570)))
        XCTAssertTrue(toolbarHit === webview || toolbarHit.isDescendant(of:webview))
        let videoHit = try XCTUnwrap(parent.hitTest(NSPoint(x:400,y:270)))
        XCTAssertTrue(videoHit === surface.input || videoHit.isDescendant(of:surface.input))
        surface.retire()
        let releasedHit = try XCTUnwrap(parent.hitTest(NSPoint(x:400,y:270)))
        XCTAssertTrue(releasedHit === webview || releasedHit.isDescendant(of:webview))
    }

    @MainActor
    func testOffsetWebViewUsesViewportCoordinates() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let parent = try XCTUnwrap(window.contentView)
        // 模拟 Tauri 内容视图与实际网页视口尺寸不同，并验证非零 bounds 原点。
        let webview = WKWebView(frame:NSRect(x:0,y:30,width:800,height:540))
        webview.setBoundsOrigin(NSPoint(x:17,y:11))
        parent.addSubview(webview)
        let surface = HiLinkaNativeSurface(bridge:RecordingInputSink(),renderer:VideoDisplayRenderer(),windowID:10)
        defer { surface.retire(); window.close() }
        try surface.attach(to:webview,rect:["x":0.0,"y":0.1,"width":1.0,"height":0.9])
        XCTAssertEqual(surface.frame.minX,17,accuracy:0.01)
        XCTAssertEqual(surface.frame.height,486,accuracy:0.01)
        XCTAssertEqual(surface.frame.minY,11 + (webview.isFlipped ? 54 : 0),accuracy:0.01)
        let toolbarPoint = NSPoint(x:webview.bounds.midX,y:webview.isFlipped ? 38 : 524)
        let toolbarHit = try XCTUnwrap(webview.hitTest(webview.convert(toolbarPoint,to:parent)))
        XCTAssertFalse(toolbarHit === surface || toolbarHit.isDescendant(of:surface))
        XCTAssertTrue(surface.superview === webview)
    }

    @MainActor
    func testFullSizeWebViewUsesSafeViewport() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1100,height:760),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let parent = try XCTUnwrap(window.contentView)
        let webview = WKWebView(frame:parent.bounds)
        webview.autoresizingMask = [.width,.height]
        parent.addSubview(webview)
        window.layoutIfNeeded()
        let viewport = webview.safeAreaRect
        XCTAssertGreaterThan(webview.safeAreaInsets.top,0,"Test must include the real titlebar safe area")
        let surface = HiLinkaNativeSurface(bridge:RecordingInputSink(),renderer:VideoDisplayRenderer(),windowID:11)
        defer { surface.retire(); window.close() }
        let toolbarHeight = 52.0
        try surface.attach(to:webview,rect:["x":0.0,"y":toolbarHeight / viewport.height,"width":1.0,"height":1 - toolbarHeight / viewport.height])
        XCTAssertEqual(surface.frame.height,viewport.height - toolbarHeight,accuracy:0.01)
        XCTAssertEqual(surface.frame.minY,viewport.minY + (webview.isFlipped ? toolbarHeight : 0),accuracy:0.01)
        let toolbarPoint = NSPoint(x:viewport.midX,y:webview.isFlipped ? viewport.minY + 40 : viewport.maxY - 40)
        let hit = try XCTUnwrap(webview.hitTest(webview.convert(toolbarPoint,to:parent)))
        XCTAssertFalse(hit === surface || hit.isDescendant(of:surface),"Native video must not intercept HTML toolbar clicks")
    }

    @MainActor
    func testRealH264DecodeAndRetirement() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("Pixel-buffer inspection requires macOS 14.4") }
        _ = NSApplication.shared
        let renderer = VideoDisplayRenderer()
        let surface = HiLinkaNativeSurface(bridge:RecordingInputSink(),renderer:renderer,windowID:7)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:400),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let parent = try XCTUnwrap(window.contentView)
        defer { surface.retire(); window.close() }
        window.orderBack(nil)
        try surface.attach(to:parent,rect:["x":0.0,"y":0.1,"width":1.0,"height":0.9])
        let data = try Data(contentsOf:XCTUnwrap(Bundle.module.url(forResource:"bars",withExtension:"h264",subdirectory:"Fixtures")))
        let packet = EncodedVideoPacket(codec:1,flags:1,windowID:7,timestampUS:1,width:640,height:360,data:data)
        surface.syncSize(width:640,height:360)
        surface.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        renderer.enqueue(packet:packet)
        // AVFoundation 在播放速率非零时不返回显示像素；让关键帧显示后暂停读取。
        try await Task.sleep(for:.milliseconds(150))
        if let timebase = renderer.displayLayer.controlTimebase { CMTimebaseSetRate(timebase, rate:0) }
        var pixels:CVPixelBuffer?
        for _ in 0..<100 {
            pixels = renderer.displayLayer.sampleBufferRenderer.displayedPixelBuffer()
            if pixels != nil { break }
            try await Task.sleep(for:.milliseconds(20))
        }
        let decoded = try XCTUnwrap(pixels,"No decoded frame: \(renderer.embeddedDiagnostics())")
        XCTAssertEqual(CVPixelBufferGetWidth(decoded),320)
        XCTAssertEqual(CVPixelBufferGetHeight(decoded),180)
        let before = renderer.embeddedDiagnostics()["samples"]
        XCTAssertNotEqual(before,"0")
        surface.retire()
        XCTAssertNil(renderer.displayLayer.superlayer)
        for _ in 0..<10 { renderer.enqueue(packet:packet) }
        try await Task.sleep(for:.milliseconds(100))
        XCTAssertEqual(renderer.embeddedDiagnostics()["retired"],"true")
        XCTAssertEqual(renderer.embeddedDiagnostics()["samples"],before,"Retired decoder accepted late packets")
    }
}
