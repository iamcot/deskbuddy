import SwiftUI
import Combine

/// Bộ sprite mèo-terminal: load 4 frame / trạng thái từ Resources/mascot.
@MainActor
enum MascotSprites {
    /// Trạng thái art khớp tên file: <state>_<frame>.png
    enum State: String, CaseIterable {
        case idle, working, attention, done, error, sleeping, talking
    }

    /// Cache ảnh đã load.
    private static var cache: [String: NSImage] = [:]

    static func frame(_ state: State, _ index: Int) -> NSImage? {
        let name = "\(state.rawValue)_\(index)"
        if let img = cache[name] { return img }
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "mascot"),
              let img = NSImage(contentsOf: url)
        else { return nil }
        cache[name] = img
        return img
    }
}

/// Số frame mỗi trạng thái (hằng, không phụ thuộc actor).
let mascotFrameCount = 4

/// Nhân vật mèo-terminal dùng sprite thật, animate qua 4 frame.
struct MascotView: View {
    var mood: MascotMood
    var isDND: Bool
    /// Số phiên tương ứng màu ring (để hiện badge đếm).
    var badgeCount: Int

    @State private var frame = 0

    /// Map mood của app → trạng thái art.
    private var artState: MascotSprites.State {
        if isDND { return .sleeping }
        switch mood {
        case .noSession: return .idle
        case .idle:      return .idle
        case .working:   return .working
        case .attention: return .attention
        case .error:     return .error
        }
    }

    /// Màu vòng ring theo đặc tả: cam=working, vàng=attention/waiting, xanh=done/idle, đỏ=error.
    private var ringColor: Color? {
        if isDND { return nil }
        switch mood {
        case .noSession: return nil
        case .working:   return Color(red: 1.0, green: 0.5, blue: 0.15)
        case .attention: return Color(red: 1.0, green: 0.78, blue: 0.2)
        case .error:     return Color(red: 0.95, green: 0.35, blue: 0.33)
        case .idle:      return Color(red: 0.42, green: 0.82, blue: 0.35)
        }
    }

    var body: some View {
        ZStack {
            // Vòng ring trạng thái (vẽ bằng code — đổi màu/đếm động)
            if let ring = ringColor {
                Circle()
                    .trim(from: 0.06, to: 0.94)
                    .stroke(ring, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(90))
                    .frame(width: 120, height: 120)
                    .opacity(0.9)
            }

            // Sprite nhân vật
            if let img = MascotSprites.frame(artState, frame) {
                Image(nsImage: img)
                    .interpolation(.none)        // giữ nét pixel-art
                    .resizable()
                    .scaledToFit()
                    .frame(width: 104, height: 104)
            } else {
                // fallback nếu thiếu asset
                RoundedRectangle(cornerRadius: 12)
                    .fill(ringColor ?? .gray)
                    .frame(width: 90, height: 90)
            }

            // Badge đếm số phiên
            if badgeCount > 1, let ring = ringColor {
                Text("\(badgeCount)")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(ring))
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .offset(x: 38, y: 34)
            }
        }
        .frame(width: 140, height: 140)
        .onReceive(ticker) { _ in
            frame = (frame + 1) % mascotFrameCount
        }
        .onChange(of: artState) { _, _ in frame = 0 }
    }

    /// Nhịp đổi frame: working/attention nhanh hơn, còn lại chậm (nhịp thở).
    private var ticker: Publishers.Autoconnect<Timer.TimerPublisher> {
        let interval: TimeInterval
        switch mood {
        case .working:   interval = 0.22
        case .attention: interval = 0.3
        default:         interval = 0.5
        }
        return Timer.publish(every: interval, on: .main, in: .common).autoconnect()
    }
}
