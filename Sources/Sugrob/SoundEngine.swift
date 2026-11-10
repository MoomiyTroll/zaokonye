import AVFoundation
import SnowCore

/// Тихие синтезированные звуки снега. Никаких аудиофайлов: каждый звук собирается из шума,
/// фильтров и синусов при запуске, в нескольких вариантах, чтобы повторы не резали слух.
@MainActor
final class SoundEngine {
    enum Sound: CaseIterable {
        case scrape, thump, tinkle, shatter, splat, hop, crash, chime
    }

    nonisolated static let sampleRate = 44_100.0
    /// Общая громкость. Снег — фон, а не событие: держим заметно ниже системных звуков.
    static let masterVolume: Float = 0.42

    let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: SoundEngine.sampleRate, channels: 1)!
    private var players: [AVAudioPlayerNode] = []
    private let wind = AVAudioPlayerNode()
    private var bank: [Sound: [AVAudioPCMBuffer]] = [:]
    private var windBuffer: AVAudioPCMBuffer?
    private var nextPlayer = 0
    private var lastPlayed: [Sound: CFTimeInterval] = [:]
    private var recent: [CFTimeInterval] = []
    private var windLevel: Float = 0
    private var windTarget: Float = 0
    private var configurationObserver: NSObjectProtocol?
    private(set) var running = false

    init(voices: Int = 8) {
        var generator = SeededRandom(seed: 0xA11CE)
        for sound in Sound.allCases {
            bank[sound] = (0..<4).compactMap { variant in
                makeBuffer(SoundSynth.render(sound, variant: variant, random: &generator))
            }
        }
        windBuffer = makeBuffer(SoundSynth.windLoop(seconds: 8, random: &generator))
        engine.mainMixerNode.outputVolume = Self.masterVolume
        for _ in 0..<voices {
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            players.append(player)
        }
        engine.attach(wind)
        engine.connect(wind, to: engine.mainMixerNode, format: format)
        wind.volume = 0
    }

    /// Запуск на реальный выход. `manualFrames` — офлайн-рендер для проверки без колонок.
    func start(manualFrames: AVAudioFrameCount? = nil) throws {
        guard !running else { return }
        if let manualFrames {
            let stereo = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2)!
            try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: manualFrames)
        }
        engine.prepare()
        try engine.start()
        running = true
        players.forEach { $0.play() }
        if let windBuffer {
            wind.scheduleBuffer(windBuffer, at: nil, options: .loops)
            wind.play()
        }
        if configurationObserver == nil, manualFrames == nil {
            // Сменились наушники/колонки — движок останавливается сам, поднимаем заново.
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.running else { return }
                    self.running = false
                    try? self.start()
                }
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        players.forEach { $0.stop() }
        wind.stop()
        engine.stop()
        windLevel = 0; wind.volume = 0
    }

    /// Ветер: 0…1 сила, метель добавляет гула. Громкость плавно догоняет цель в `tick`.
    func setWind(strength: Double, blizzard: Bool, audible: Bool) {
        guard audible else { windTarget = 0; return }
        let base = min(1, max(0, strength)) * 0.55 + (blizzard ? 0.38 : 0)
        windTarget = Float(min(0.8, base * 0.5))
    }

    /// Вызывается ~30 раз в секунду.
    func tick() {
        guard running else { return }
        windLevel += (windTarget - windLevel) * 0.04
        if abs(windLevel - wind.volume) > 0.001 { wind.volume = windLevel }
    }

    /// `pan` — от −1 (левый край всех экранов) до 1 (правый).
    func play(_ event: SnowEvent, pan: Float) {
        guard running, let (sound, volume) = Self.voice(for: event) else { return }
        play(sound, volume: volume, pan: pan)
    }

    func play(_ sound: Sound, volume: Float, pan: Float) {
        guard running, let variants = bank[sound], !variants.isEmpty else { return }
        let now = CACurrentMediaTime()
        // Не чаще одного звука одного типа за интервал и не больше 7 звуков в секунду всего.
        if let last = lastPlayed[sound], now - last < Self.minimumGap(sound) { return }
        recent.removeAll { now - $0 > 1 }
        guard recent.count < 7 else { return }
        recent.append(now); lastPlayed[sound] = now
        let player = players[nextPlayer % players.count]
        nextPlayer += 1
        player.volume = min(1, max(0, volume)) * Float.random(in: 0.85...1)
        player.pan = min(0.85, max(-0.85, pan))
        player.scheduleBuffer(variants.randomElement()!, at: nil, options: .interrupts)
        if !player.isPlaying { player.play() }
    }

    static func voice(for event: SnowEvent) -> (Sound, Float)? {
        switch event {
        case let .scraped(_, amount): return (.scrape, Float(min(1, max(0.25, amount / 40))))
        case let .chunkLanded(_, size): return (.thump, Float(min(1, max(0.15, size.squareRoot() / 20))))
        case .driftShaken: return (.crash, 0.45)
        case .icicleBroke: return (.tinkle, 0.7)
        case .icicleShattered: return (.shatter, 0.75)
        case .snowballSplat: return (.splat, 0.8)
        case .snowmanJumped: return (.hop, 0.5)
        case .snowmanShattered: return (.crash, 0.9)
        case .snowmanAssembled: return (.chime, 0.6)
        }
    }

    private static func minimumGap(_ sound: Sound) -> CFTimeInterval {
        switch sound {
        case .scrape: return 0.14
        case .thump: return 0.07
        case .chime: return 1
        case .hop: return 0.2
        default: return 0.09
        }
    }

    private func makeBuffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }
}

/// Процедурный синтез. Всё моно, 44,1 кГц, пик нормализован, края сглажены — без щелчков.
enum SoundSynth {
    static let rate = SoundEngine.sampleRate

    static func render(_ sound: SoundEngine.Sound, variant: Int, random: inout SeededRandom) -> [Float] {
        let v = Double(variant)
        var out: [Float]
        switch sound {
        case .scrape:
            // Хруст: сотни микро-зёрен полосового шума, гуще в середине.
            out = grains(seconds: 0.2 + 0.03 * v, count: 70 + variant * 12, grain: 0.004, center: 2600 + 300 * v,
                         q: 1.1, shape: { t in sin(.pi * t) }, random: &random)
            out = lowpass(out, cutoff: 6500)
            scale(&out, peak: 0.55)
        case .thump:
            // Мягкий удар: падающий по высоте синус + глухой шум.
            let n = samples(0.26)
            let f0 = 92 + 10 * v
            var body = [Float](repeating: 0, count: n)
            var phase = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                phase += 2 * .pi * (f0 * (0.55 + 0.45 * exp(-t * 28))) / rate
                body[i] = Float(sin(phase) * exp(-t * 17))
            }
            var dust = lowpass(noise(n, random: &random), cutoff: 420)
            envelope(&dust, attack: 0.002, decay: 0.05)
            out = mix(body, dust, 0.8)
            scale(&out, peak: 0.6)
        case .tinkle:
            out = bells(notes: [(0, 2900 + 220 * v)], decay: 3.8, partials: [1, 2.76, 5.4], random: &random, seconds: 0.55)
            scale(&out, peak: 0.42)
        case .shatter:
            var notes: [(Double, Double)] = []
            for i in 0..<(5 + variant) {
                notes.append((Double(i) * (0.018 + random.next() * 0.03), 2400 + random.next() * 3200))
            }
            out = bells(notes: notes, decay: 6.5, partials: [1, 2.32, 4.25], random: &random, seconds: 0.6)
            var crack = highpass(noise(out.count, random: &random), cutoff: 3500)
            envelope(&crack, attack: 0.001, decay: 0.02)
            out = mix(out, crack, 0.5)
            scale(&out, peak: 0.42)
        case .splat:
            // Мокрый шлепок: шум, у которого фильтр быстро «закрывается», и короткий «плюх».
            let n = samples(0.2)
            var wet = noise(n, random: &random)
            wet = sweepLowpass(wet, from: 3800 + 300 * v, to: 300, rate: 26)
            envelope(&wet, attack: 0.003, decay: 0.045)
            var plop = [Float](repeating: 0, count: n)
            var phase = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                phase += 2 * .pi * (200 - 110 * min(1, t * 18) + 12 * v) / rate
                plop[i] = Float(sin(phase) * exp(-t * 30))
            }
            out = mix(wet, plop, 0.55)
            scale(&out, peak: 0.55)
        case .hop:
            // Маленький «боинг»: тон скользит вверх и чуть дрожит.
            let n = samples(0.2)
            out = [Float](repeating: 0, count: n)
            var phase = 0.0
            for i in 0..<n {
                let t = Double(i) / rate
                let f = 260 + 300 * (1 - exp(-t * 22)) + 14 * sin(t * 2 * .pi * 28) + 20 * v
                phase += 2 * .pi * f / rate
                out[i] = Float((sin(phase) + 0.18 * sin(2 * phase)) * min(1, t / 0.006) * exp(-t * 15))
            }
            scale(&out, peak: 0.4)
        case .crash:
            // Рассыпается: много зёрен пониже хруста + удар.
            var crumbs = grains(seconds: 0.45, count: 140 + variant * 15, grain: 0.007, center: 1400 + 200 * v, q: 0.9,
                                shape: { t in exp(-t * 3.2) }, random: &random)
            crumbs = lowpass(crumbs, cutoff: 4200)
            var thump = render(.thump, variant: variant, random: &random)
            thump += [Float](repeating: 0, count: max(0, crumbs.count - thump.count))
            out = mix(crumbs, Array(thump.prefix(crumbs.count)), 0.8)
            scale(&out, peak: 0.6)
        case .chime:
            // Волшебный перезвон: арпеджио до-ми-соль-до, с переливом вверх.
            let root = 1046.5 * pow(2, v / 12)
            let notes = [0.0, 4, 7, 12, 16].enumerated().map { index, step in
                (Double(index) * 0.075, root * pow(2, step / 12))
            }
            out = bells(notes: notes, decay: 3.2, partials: [1, 2.0, 3.01], random: &random, seconds: 1.3)
            scale(&out, peak: 0.38)
        }
        fadeEdges(&out)
        return out
    }

    /// Ветер: шум через медленно гуляющий полосовой фильтр. Циклы модуляции целые — петля без шва.
    static func windLoop(seconds: Double, random: inout SeededRandom) -> [Float] {
        let n = samples(seconds)
        let source = noise(n, random: &random)
        var out = [Float](repeating: 0, count: n)
        var low = 0.0, band = 0.0
        for i in 0..<n {
            let t = Double(i) / Double(n)
            let center = 520 + 260 * sin(2 * .pi * t * 2) + 140 * sin(2 * .pi * t * 5 + 1.3)
            let f = 2 * sin(.pi * center / rate)
            // State-variable фильтр, q ≈ 2.
            let high = Double(source[i]) - low - 0.5 * band
            band += f * high
            low += f * band
            let gust = 0.6 + 0.4 * sin(2 * .pi * t * 3 + 0.7)
            out[i] = Float(band * gust)
        }
        // Сшиваем конец с началом перекрёстным затуханием.
        let fade = samples(0.5)
        for i in 0..<fade {
            let w = Float(i) / Float(fade)
            out[i] = out[i] * w + out[n - fade + i] * (1 - w)
        }
        out.removeLast(fade)
        scale(&out, peak: 0.5)
        return out
    }

    // MARK: Building blocks

    static func samples(_ seconds: Double) -> Int { Int(seconds * rate) }

    static func noise(_ count: Int, random: inout SeededRandom) -> [Float] {
        (0..<count).map { _ in Float(random.next() * 2 - 1) }
    }

    static func lowpass(_ input: [Float], cutoff: Double) -> [Float] {
        let a = Float(1 - exp(-2 * .pi * cutoff / rate))
        var y: Float = 0
        return input.map { y += a * ($0 - y); return y }
    }

    static func highpass(_ input: [Float], cutoff: Double) -> [Float] {
        let low = lowpass(input, cutoff: cutoff)
        return zip(input, low).map { $0 - $1 }
    }

    static func sweepLowpass(_ input: [Float], from: Double, to: Double, rate decay: Double) -> [Float] {
        var y: Float = 0
        return input.enumerated().map { index, x in
            let t = Double(index) / rate
            let cutoff = to + (from - to) * exp(-t * decay)
            let a = Float(1 - exp(-2 * .pi * cutoff / rate))
            y += a * (x - y)
            return y
        }
    }

    /// Двухполюсный полосовой фильтр (RBJ).
    static func bandpass(_ input: [Float], center: Double, q: Double) -> [Float] {
        let w = 2 * .pi * center / rate
        let alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha
        let b0 = alpha / a0, b2 = -alpha / a0
        let a1 = -2 * cos(w) / a0, a2 = (1 - alpha) / a0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        return input.map { sample in
            let x = Double(sample)
            let y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return Float(y)
        }
    }

    static func grains(seconds: Double, count: Int, grain: Double, center: Double, q: Double,
                       shape: (Double) -> Double, random: inout SeededRandom) -> [Float] {
        let n = samples(seconds)
        var out = [Float](repeating: 0, count: n)
        let length = samples(grain)
        for _ in 0..<count {
            let at = Int(random.next() * Double(n - length))
            let level = shape(Double(at) / Double(n)) * (0.25 + 0.75 * random.next() * random.next())
            let width = Int(Double(length) * (0.5 + random.next()))
            for i in 0..<width where at + i < n {
                let env = sin(.pi * Double(i) / Double(width))
                out[at + i] += Float((random.next() * 2 - 1) * env * level)
            }
        }
        return bandpass(out, center: center, q: q)
    }

    static func bells(notes: [(Double, Double)], decay: Double, partials: [Double],
                      random: inout SeededRandom, seconds: Double) -> [Float] {
        let n = samples(seconds)
        var out = [Float](repeating: 0, count: n)
        for (start, frequency) in notes {
            let offset = samples(start)
            for (index, ratio) in partials.enumerated() {
                let f = frequency * ratio
                guard f < rate * 0.45 else { continue }
                let amplitude = 1 / Double(index + 1) / (index == 0 ? 1 : 1.6)
                let phase0 = random.next() * 2 * .pi
                let d = decay * (1 + Double(index) * 0.9)
                for i in 0..<(n - offset) {
                    let t = Double(i) / rate
                    out[offset + i] += Float(sin(2 * .pi * f * t + phase0) * amplitude * exp(-t * d) * min(1, t / 0.002))
                }
            }
        }
        return out
    }

    static func envelope(_ x: inout [Float], attack: Double, decay: Double) {
        for i in x.indices {
            let t = Double(i) / rate
            x[i] *= Float(min(1, t / attack) * exp(-t / decay))
        }
    }

    static func mix(_ a: [Float], _ b: [Float], _ amount: Float) -> [Float] {
        let n = max(a.count, b.count)
        return (0..<n).map { i in (i < a.count ? a[i] : 0) + (i < b.count ? b[i] * amount : 0) }
    }

    static func scale(_ x: inout [Float], peak: Float) {
        let current = x.reduce(0) { max($0, abs($1)) }
        guard current > 0 else { return }
        let gain = peak / current
        for i in x.indices { x[i] *= gain }
    }

    static func fadeEdges(_ x: inout [Float]) {
        let fade = min(x.count / 4, samples(0.004))
        guard fade > 0 else { return }
        for i in 0..<fade {
            let w = Float(i) / Float(fade)
            x[i] *= w
            x[x.count - 1 - i] *= w
        }
    }
}
