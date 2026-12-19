import ReplayKit
import UIKit
import CoreImage
import QuartzCore

/// ReplayKit 屏幕广播扩展：把屏幕画面压成 JPEG（宽≤600 / 最高 10fps）通过 WebSocket 推给服务器，
/// 服务器转发给通话对方（对方在网页/安卓 App 的通话界面里看 canvas）。
/// 令牌通过系统剪贴板从主 App 传入（"jishi-screen|<token>|<wss-url>"），不走 App Group。
class SampleHandler: RPBroadcastSampleHandler {
    private var ws: URLSessionWebSocketTask?
    private var session: URLSession?
    private var busy = false
    private var lastSent: CFTimeInterval = 0
    private let ctx = CIContext()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let raw = UIPasteboard.general.string, raw.hasPrefix("jishi-screen|") else {
            finishWith("没有拿到共享令牌：请回到闲创铺重新点一次「共享屏幕」")
            return
        }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let url = URL(string: parts[2]) else {
            finishWith("共享令牌格式不对：请回到闲创铺重新点一次「共享屏幕」")
            return
        }
        let conf = URLSessionConfiguration.default
        conf.timeoutIntervalForRequest = 20
        session = URLSession(configuration: conf)
        let task = session!.webSocketTask(with: url)
        ws = task
        task.resume()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let ws = ws else { return }
        let t = CACurrentMediaTime()
        if t - lastSent < 0.1 || busy { return }   // 最高 10fps；上一帧没发完就丢帧
        lastSent = t
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: pb)
        let w = ci.extent.width
        guard w > 1 else { return }
        let scale = min(CGFloat(1.0), CGFloat(600.0) / w)
        let out = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ctx.createCGImage(out, from: out.extent) else { return }
        let img = UIImage(cgImage: cg)
        guard let jpeg = img.jpegData(compressionQuality: 0.45), jpeg.count < 600_000 else { return }
        let b64 = jpeg.base64EncodedString()
        let text = "{\"t\":\"f\",\"d\":\"" + b64 + "\"}"
        busy = true
        ws.send(.string(text)) { [weak self] _ in self?.busy = false }
    }

    override func broadcastFinished() {
        ws?.cancel(with: .goingAway, reason: nil)
        ws = nil
        session?.invalidateAndCancel()
        session = nil
        UIPasteboard.general.string = nil
    }

    private func finishWith(_ msg: String) {
        let e = NSError(domain: "JishiScreen", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
        finishBroadcastWithError(e)
    }
}
