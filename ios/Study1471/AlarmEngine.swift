import AVFoundation
import UIKit

/// 무음 모드(벨/진동 스위치)에서도 소리를 내기 위한 알람 엔진.
///
/// iOS 는 일반 알림음을 무음 스위치로 막는다. 이를 뚫는 공식 수단은
/// Critical Alerts 하나뿐인데, 유료 개발자 계정 + Apple 의 개별 승인이 필요하다.
///
/// 그래서 시중 알람 앱들이 쓰는 방식을 그대로 쓴다:
///   1) UIBackgroundModes = audio 로 백그라운드 오디오를 켜고
///   2) AVAudioSession 카테고리를 .playback 으로 둔 채 들리지 않는 소리를 무한 루프로 재생해
///      앱이 백그라운드에서 잠들지 않게 붙잡아 두고
///   3) 알람 시각에 타이머로 실제 소리를 재생한다.
///
/// .playback 카테고리로 나는 소리는 무음 스위치의 영향을 받지 않는다.
/// 한계: 사용자가 앱 전환기에서 앱을 완전히 종료하거나, 기기를 재부팅하거나,
/// iOS 가 메모리 압박으로 앱을 내리면 이 경로는 끊긴다. 그래서 OS 예약 알림
/// (UNUserNotificationCenter) 을 항상 함께 걸어 둔다 — 그쪽은 앱이 죽어도 울린다.
final class AlarmEngine: NSObject {

    static let shared = AlarmEngine()

    struct Item {
        let at: Date
        let sound: String?      // 번들의 .caf 파일명. nil 이면 기본 차임
        let speak: String?      // "목소리" 선택 시 읽어 줄 문장 (과목·회차가 들어간다)
    }

    private(set) var isLoud = false          // 무음 모드 관통 사용 여부
    private var items: [Item] = []

    private var keepAlive: AVAudioPlayer?
    private var ringer: AVAudioPlayer?
    private var preview: AVAudioPlayer?
    private var armTimer: DispatchSourceTimer?
    private var vibrateTimer: Timer?
    private var stopTimer: Timer?
    private var previewGen: UInt64 = 0

    private let RING_SECONDS: TimeInterval = 40

    // MARK: - 설정

    /// 무음 모드 관통을 켜고 끈다.
    func setLoud(_ on: Bool) {
        guard on != isLoud else { return }
        isLoud = on
        if on {
            activateSession()
            startKeepAlive()
            arm()
        } else {
            stopRinging()
            armTimer?.cancel(); armTimer = nil
            keepAlive?.stop(); keepAlive = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// 예약 목록이 바뀔 때마다 호출한다.
    func update(_ items: [Item]) {
        self.items = items.filter { $0.at.timeIntervalSinceNow > 1 }.sorted { $0.at < $1.at }
        if isLoud { arm() }
    }

    /// 소리 미리 듣기. 무음 모드에서도 들리도록 같은 세션을 쓴다.
    /// 실제 알림에서 나는 그 파일을 그대로 들려준다 (목소리도 마찬가지).
    func playPreview(_ sound: String?, speak: String? = nil) {
        previewGen &+= 1
        let gen = previewGen

        Self.synth.stopSpeaking(at: .immediate)
        preview?.stop()
        activateSession()

        guard let url = Self.url(for: sound),
              let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.volume = 1.0
        p.prepareToPlay()
        p.play()
        preview = p

        // 재생이 끝난 뒤에만 세션을 놓아준다. 중간에 끄면 소리가 잘린다.
        // 더 최신 미리 듣기가 시작됐으면(gen 불일치) 이 작업은 버린다.
        guard !isLoud else { return }
        let release = p.duration + 0.8
        DispatchQueue.main.asyncAfter(deadline: .now() + release) { [weak self] in
            guard let self, gen == self.previewGen else { return }
            self.releaseSessionIfIdle()
        }
    }

    /// 아무것도 울리거나 말하고 있지 않을 때만 세션을 놓는다.
    private func releaseSessionIfIdle() {
        guard !isLoud,
              ringer?.isPlaying != true,
              preview?.isPlaying != true,
              !Self.synth.isSpeaking else { return }
        try? AVAudioSession.sharedInstance()
            .setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 세션 / keep-alive

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        // .mixWithOthers: 사용자가 듣던 음악을 끊지 않는다.
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    private func startKeepAlive() {
        guard keepAlive == nil,
              let url = Bundle.main.url(forResource: "silence", withExtension: "caf"),
              let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.numberOfLoops = -1
        p.volume = 0.01
        p.play()
        keepAlive = p
    }

    // MARK: - 타이머

    private func arm() {
        armTimer?.cancel(); armTimer = nil
        guard let next = items.first(where: { $0.at.timeIntervalSinceNow > 0.5 }) else { return }

        let delay = next.at.timeIntervalSinceNow
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + delay, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.fire(next.sound, speak: next.speak)
            self.items.removeAll { $0.at <= next.at }
            self.arm()                      // 다음 건을 다시 건다
        }
        t.resume()
        armTimer = t
    }

    // MARK: - 울리기

    private func fire(_ sound: String?, speak: String? = nil) {
        activateSession()

        vibrateTimer?.invalidate()
        vibrateTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: true) { _ in
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        stopTimer?.invalidate()
        stopTimer = Timer.scheduledTimer(withTimeInterval: RING_SECONDS, repeats: false) { [weak self] _ in
            self?.stopRinging()
        }

        // "목소리"는 녹음된 문장을 먼저 끝까지 들려준 뒤,
        // 과목·회차가 들어간 문장을 이어서 읽어 준다. 겹치면 서로를 묻으므로 겹치지 않게 띄운다.
        if sound == "voice" {
            ringer?.stop()
            var next = 0.0
            if let url = Self.url(for: "voice"),
               let p = try? AVAudioPlayer(contentsOf: url) {
                p.volume = 1.0; p.prepareToPlay(); p.play(); ringer = p
                next = p.duration + 0.6
            }
            if let text = speak, !text.isEmpty {
                while next < RING_SECONDS - 4 {
                    let at = next
                    DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak self] in
                        guard self?.stopTimer != nil else { return }   // 이미 멈췄으면 그만
                        Self.say(text)
                    }
                    next += 7.5
                }
            }
            return
        }

        guard let url = Self.url(for: sound) else { return }

        ringer?.stop()
        ringer = try? AVAudioPlayer(contentsOf: url)
        guard let r = ringer else { return }
        r.volume = 1.0
        // 짧은 소리는 반복해서 최소 RING_SECONDS 동안 울리게 한다.
        r.numberOfLoops = r.duration > 0 ? max(0, Int(RING_SECONDS / r.duration) - 1) : 0
        r.play()
    }

    /// 기기에 설치된 한국어 음성으로 다정하게 읽는다.
    private static let synth = AVSpeechSynthesizer()
    static func say(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 0.88   // 또박또박, 서두르지 않게
        u.pitchMultiplier = 1.03
        u.volume = 1.0
        synth.speak(u)
    }

    /// 사용자가 앱을 열거나 알림을 처리하면 멈춘다.
    func stopRinging() {
        ringer?.stop(); ringer = nil
        Self.synth.stopSpeaking(at: .immediate)
        vibrateTimer?.invalidate(); vibrateTimer = nil
        stopTimer?.invalidate(); stopTimer = nil
    }

    var isRinging: Bool { ringer?.isPlaying == true }

    // MARK: -

    static let sounds = ["chime", "marimba", "bell", "drop", "alarm", "voice"]

    private static func url(for sound: String?) -> URL? {
        let name = (sound.map { ($0 as NSString).deletingPathExtension } ?? "chime")
        let safe = sounds.contains(name) ? name : "chime"
        return Bundle.main.url(forResource: safe, withExtension: "caf")
    }
}
