// Created by Василий Маслов on 15.11.2026.
import UIKit

@main final class ProbeApp: UIResponder, UIApplicationDelegate {
    static func main() {
        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv,
                          NSStringFromClass(ProbeApplication.self), NSStringFromClass(ProbeApp.self))
    }

    func application(
        _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = ProbeScene.self
        return configuration
    }
}

final class ProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let screen = ProbeScreen()
        window.rootViewController = screen
        (UIApplication.shared as? ProbeApplication)?.observeTouches = { [weak screen] event in screen?.observeScrollTouches(event) }
        self.window = window
        window.makeKeyAndVisible()
    }
}

/// Sample the application boundary before UIKit dispatches the touches to the scroll recognizer.
final class ProbeApplication: UIApplication {
    var observeTouches: ((UIEvent) -> Void)?

    override func sendEvent(_ event: UIEvent) {
        if event.type == .touches { observeTouches?(event) }
        super.sendEvent(event)
    }
}

final class ProbeScreen: UIViewController, UIScrollViewDelegate {
    let marks = (0..<4).map { _ in UIView() }
    var values = [false, false, false, false]
    private var markedScroll = false
    private let trace = ScrollTrace()
    private weak var scrollArea: UIScrollView?
    func flip(_ index: Int) {
        values[index].toggle()
        marks[index].backgroundColor = values[index] ? UIColor(red: 0.06, green: 0.88, blue: 0.30, alpha: 1) :
            UIColor(red: 0.82, green: 0.07, blue: 0.56, alpha: 1)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let width = view.bounds.width
        let markWidth = width / 5
        for index in marks.indices {
            let mark = marks[index]
            mark.frame = CGRect(x: CGFloat(index + 1) * markWidth - 20, y: 124, width: 40, height: 34)
            mark.isAccessibilityElement = true
            mark.accessibilityLabel = ["Tap marker", "Drag marker", "Scroll marker", "Text marker"][index]
            view.addSubview(mark)
            flip(index)
        }
        let text = UITextField(frame: CGRect(x: 28, y: 176, width: width - 56, height: 44))
        text.placeholder = "Latency probe"
        text.borderStyle = .roundedRect
        text.autocorrectionType = .no
        text.autocapitalizationType = .none
        text.keyboardType = .asciiCapable
        text.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        view.addSubview(text)

        let gesture = ProbeTouch(frame: CGRect(x: 22, y: 246, width: width - 44, height: 126))
        gesture.backgroundColor = .systemTeal.withAlphaComponent(0.34)
        gesture.label.text = "Tap or drag here"
        gesture.label.frame = gesture.bounds
        gesture.addSubview(gesture.label)
        gesture.onTap = { [weak self] in self?.flip(0) }
        gesture.onMove = { [weak self] in self?.flip(1) }
        view.addSubview(gesture)

        let scroll = UIScrollView(frame: CGRect(x: 22, y: 390, width: width - 44, height: 136))
        scroll.decelerationRate = .fast
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: 18_000)
        for row in 0..<300 {
            let label = UILabel(frame: CGRect(x: 0, y: row * 60, width: Int(scroll.bounds.width), height: 58))
            label.text = "Scroll row \(row)"
            label.textAlignment = .center
            label.backgroundColor = row.isMultiple(of: 2) ? .systemGray5 : .systemGray6
            scroll.addSubview(label)
        }
        scroll.contentOffset.y = 9_000
        scroll.delegate = self
        view.addSubview(scroll)
        scrollArea = scroll
        trace.install(in: view)
    }
    @objc func textChanged() { flip(3) }
    // MARK: - Scroll timing

    func observeScrollTouches(_ event: UIEvent) {
        guard let scrollArea else { return }
        for touch in event.allTouches ?? [] {
            let location = touch.location(in: view)
            if touch.phase == .began {
                if scrollArea.frame.contains(location) {
                    trace.begin(touch)
                    markedScroll = false
                }
            } else if touch.phase == .moved || touch.phase == .ended {
                trace.update(touch)
            }
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        trace.beginDragging()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard trace.hasMovement, !markedScroll else { return }
        markedScroll = true
        trace.publish()
        flip(2)
    }

    // Leave a stationary baseline between independent wheel gestures.
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        targetContentOffset.pointee = scrollView.contentOffset
    }
}

// MARK: - Clock marks in the composited frame

/// The simulator and the macOS video helper share Darwin's uptime clock. Three luma rows
/// carry six 24-bit millisecond timestamps, sampled in the same frame as the color mark.
final class ScrollTrace {
    private let logURL = URL.documentsDirectory.appending(path: "scroll-timing.jsonl")
    private let logQueue = DispatchQueue(label: "LatencyProbe.scroll-log")
    private var cells: [[CALayer]] = []
    private weak var touch: UITouch?
    private var began: UInt64 = 0
    private var firstMove: UInt64 = 0
    private var firstEvent: UInt64 = 0
    private var latest: UInt64 = 0
    private var dragging: UInt64 = 0

    private var now: UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }
    var hasMovement: Bool { firstMove > 0 }

    func install(in view: UIView) {
        let count = 52
        let pitch: CGFloat = 6
        let x = (view.bounds.width - CGFloat(count) * pitch) / 2
        for row in 0..<3 {
            cells.append((0..<count).map { column in
                let cell = CALayer()
                cell.frame = CGRect(x: x + CGFloat(column) * pitch, y: CGFloat(286 + row * 8), width: pitch, height: 8)
                cell.backgroundColor = UIColor.black.cgColor
                view.layer.addSublayer(cell)
                return cell
            })
        }
    }

    func begin(_ touch: UITouch) {
        self.touch = touch
        began = now
        firstMove = 0
        firstEvent = 0
        latest = began
        dragging = 0
    }

    func update(_ touch: UITouch) {
        guard self.touch === touch else { return }
        latest = now
        if firstMove == 0, touch.phase == .moved {
            firstMove = latest
            firstEvent = UInt64(touch.timestamp * 1000)
        }
    }

    func beginDragging() { dragging = now }

    func publish() {
        guard firstMove > 0, dragging > 0, !cells.isEmpty else { return }
        let values = [began, firstMove, firstEvent, latest, dragging, now]
        record(values)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (row, pair) in cells.enumerated() {
            let word = (UInt64(0b1011) << 48) | ((values[2 * row] & 0xffffff) << 24) | (values[2 * row + 1] & 0xffffff)
            for (column, cell) in pair.enumerated() {
                cell.backgroundColor = (word >> (51 - column)) & 1 == 0 ? UIColor.black.cgColor : UIColor.white.cgColor
            }
        }
        CATransaction.commit()
    }

    private func record(_ values: [UInt64]) {
        let logURL = logURL
        logQueue.async {
            guard let json = try? JSONEncoder().encode(values) else { return }
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
            guard let file = try? FileHandle(forWritingTo: logURL) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: json + Data([10]))
        }
    }
}

final class ProbeTouch: UIView {
    let label: UILabel = {
        let label = UILabel()
        label.textAlignment = .center
        return label
    }()
    var onTap: (() -> Void)?
    var onMove: (() -> Void)?
    var moved = false
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { moved = false }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !moved else { return }
        moved = true
        onMove?()
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !moved { onTap?() }
    }
}
