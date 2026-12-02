import AVFoundation
import CoreImage
import SwiftUI
import UIKit

// 1202 #6721 视频通话：她这边的镜头 + 取帧。照 Cheiineeey/callhome-video 01 章做（他那一格的画面她说先不做）。
//
// 链路：镜头开着时每 0.5 秒存一张小 JPEG（长边 640）+ 一张 16×16 灰度缩略图；
// 她说完一段（按住说松手 / 打字发出），take() 从「上一轮取帧之后到现在」里挑几张，
// 跟这一段一起送 /call/say 的 video 字段，服务端存进 attachments、把路径给他看。
//
// ‼️坑（都是仓库里写过的，别再踩）：
// - automaticallyConfiguresApplicationAudioSession 必须关，不然一开镜头声音被甩回听筒（02 坑 2.1）
// - 关镜头当场清缓冲和钉住的，关之后晚到的帧也不收（01 坑 1.2）
// - 预览只有一个 layer，大小窗对调挪的是位置，不是再建一个（02 第 5 节）

/// 镜头四种状态。unchosen 和 off 要分开——服务端跟他说的话不一样（04 坑 4.4）
enum CallCameraChoice: String {
    case unchosen, off, front, back
    var isOn: Bool { self == .front || self == .back }
}

/// take() 交出来的一轮画面
struct CallShot {
    let jpegs: [Data]
    let pinned: Int        // 前几张是她长按 / 眼睛键钉住的
}

final class CallCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "alcove.callcam")
    private let output = AVCaptureVideoDataOutput()
    private let ci = CIContext(options: [.cacheIntermediates: false])

    private struct Frame {
        let id: Int
        let at: Date
        let jpeg: Data
        let thumb: [UInt8]
        let motion: Float      // 跟上一张差多少，越小越清楚
    }

    // 下面这些只在 queue 上碰
    private var frames: [Frame] = []
    private var pinned: [Frame] = []
    private var nextID = 0
    private var lastThumb: [UInt8] = []
    private var lastTake = Date.distantPast
    private var wanted = false

    /// 一轮最多几张（01 第 2 节：封顶做成设置；服务端也只收 6 张）
    static var maxFrames: Int {
        let v = UserDefaults.standard.integer(forKey: "callCameraMaxFrames")
        return v > 0 ? min(v, 6) : 6
    }
    /// 跟这一段第一张差这么多才算换了场景（16×16 灰度逐点差的平均，0…255）。仓库也说阈值还没校准
    private static let sceneCut: Float = 28
    /// 缓冲最多留多久（0.5 秒一张）。她一段话说超过 45 秒，前面的就不要了
    private static let keep = 90

    /// 镜头起落会碰音频路线：回主线程叫通话页把扬声器按回去
    var onRouteTouched: (() -> Void)?

    override init() {
        super.init()
        session.automaticallyConfiguresApplicationAudioSession = false
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
    }

    /// 权限：第一次开镜头系统会弹窗（去不掉）；拒绝过就回 false
    static func ensureAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func use(_ lens: AVCaptureDevice.Position) {
        queue.async { [self] in
            wanted = true
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            if let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: lens),
               let input = try? AVCaptureDeviceInput(device: dev),
               session.canAddInput(input) {
                session.addInput(input)
            }
            if !session.outputs.contains(output), session.canAddOutput(output) {
                session.addOutput(output)
            }
            session.sessionPreset = .medium
            if let conn = output.connection(with: .video) {
                if conn.isVideoRotationAngleSupported(90) { conn.videoRotationAngle = 90 }
                if conn.isVideoMirroringSupported {
                    conn.automaticallyAdjustsVideoMirroring = false
                    conn.isVideoMirrored = (lens == .front)   // 跟她在小窗里看到的一致
                }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            // 换镜头：前置拍的跟后置拍的不是一回事，旧的别混进来；钉住的是她特意给的，留着
            frames.removeAll()
            lastThumb = []
            let cb = onRouteTouched
            DispatchQueue.main.async { cb?() }
        }
    }

    func stop() {
        queue.async { [self] in
            wanted = false
            frames.removeAll()          // 当场清：关镜头后那一句不能带上关之前的图（01 坑 1.2）
            pinned.removeAll()
            lastThumb = []
            if session.isRunning { session.stopRunning() }
            let cb = onRouteTouched
            DispatchQueue.main.async { cb?() }
        }
    }

    /// 钉住当下这一帧。最多两张，再钉挤掉最早的；同一帧钉两次不算两张。
    /// 没画面返回 nil（界面就别闪），有就返回现在钉了几张
    func pin() -> Int? {
        queue.sync {
            guard wanted, let last = frames.last else { return nil }
            if !pinned.contains(where: { $0.id == last.id }) {
                pinned.append(last)
                if pinned.count > 2 { pinned.removeFirst(pinned.count - 2) }
            }
            return pinned.count
        }
    }

    var pinnedCount: Int { queue.sync { pinned.count } }

    /// 这一轮给他的几张（01 第 2 节）：窗口是上一轮取帧之后到现在；名额按场景给、不按时长给。
    /// 钉住的排最前，合计封顶，超了留最新的自动帧。镜头没开 / 一张都没有 → nil
    func take() -> CallShot? {
        queue.sync {
            guard wanted else { pinned.removeAll(); return nil }
            let cap = Self.maxFrames
            var picks: [Frame] = []
            // 每段场景挑动得最少的一张
            var segStart: Frame?
            var best: Frame?
            for f in frames {
                if let s = segStart, Self.diff(s.thumb, f.thumb) <= Self.sceneCut {
                    if f.motion < (best?.motion ?? .infinity) { best = f }
                } else {
                    if let b = best { picks.append(b) }
                    segStart = f
                    best = f
                }
            }
            if let b = best { picks.append(b) }
            // 只有一个场景、她又说了超过 12 秒：多给一张开头
            if picks.count == 1, let first = frames.first, let last = frames.last,
               last.at.timeIntervalSince(first.at) > 12 {
                let opening = frames.prefix(3).min { $0.motion < $1.motion }
                if let o = opening, o.id != picks[0].id { picks.insert(o, at: 0) }
            }
            let pins = Array(pinned.suffix(cap))
            picks.removeAll { p in pins.contains { $0.id == p.id } }
            let room = max(0, cap - pins.count)
            if picks.count > room { picks = Array(picks.suffix(room)) }
            let out = pins + picks
            // 窗口从这里重新算；留最后一张垫底，她紧接着又开口也不至于一张没有
            if let last = frames.last { frames = [last] }
            pinned.removeAll()
            lastTake = Date()
            guard !out.isEmpty else { return nil }
            return CallShot(jpegs: out.map(\.jpeg), pinned: pins.count)
        }
    }

    /// 他说 ⟪看一眼⟫：只要当下一张，最近三张里最清楚的
    func glance() -> Data? {
        queue.sync {
            guard wanted else { return nil }
            return frames.suffix(3).min { $0.motion < $1.motion }?.jpeg
        }
    }

    // MARK: 取帧

    private var lastGrab = Date.distantPast

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard wanted, Date().timeIntervalSince(lastGrab) >= 0.5,
              let px = CMSampleBufferGetImageBuffer(sb) else { return }
        lastGrab = Date()
        var img = CIImage(cvPixelBuffer: px)
        let scale = min(1, 640 / max(img.extent.width, img.extent.height))
        img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        guard let cg = ci.createCGImage(img, from: img.extent),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.55) else { return }
        let thumb = grayThumb(img)
        let motion = lastThumb.isEmpty ? 0 : Self.diff(lastThumb, thumb)
        lastThumb = thumb
        nextID += 1
        frames.append(Frame(id: nextID, at: Date(), jpeg: jpeg, thumb: thumb, motion: motion))
        if frames.count > Self.keep { frames.removeFirst(frames.count - Self.keep) }
    }

    private static func diff(_ a: [UInt8], _ b: [UInt8]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var d = 0
        for i in 0..<a.count { d += abs(Int(a[i]) - Int(b[i])) }
        return Float(d) / Float(a.count)
    }

    /// 16×16 灰度，只用来比两张差多少
    private func grayThumb(_ img: CIImage) -> [UInt8] {
        let s = 16 / max(img.extent.width, img.extent.height)
        let small = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
            .applyingFilter("CIPhotoEffectMono")
        var buf = [UInt8](repeating: 0, count: 16 * 16 * 4)
        ci.render(small, toBitmap: &buf, rowBytes: 16 * 4,
                  bounds: CGRect(x: small.extent.minX, y: small.extent.minY, width: 16, height: 16),
                  format: .RGBA8, colorSpace: nil)
        return stride(from: 0, to: buf.count, by: 4).map { buf[$0] }
    }
}

/// 她自己那一格的取景。只建一个，大小窗对调时挪它的位置（02 第 5 节）
struct CallCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.backgroundColor = .black
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
