import Foundation

/// 音效工坊内部二级导航（四扬声器 | AI 降噪麦）
enum AudioStudioSubTab: String, CaseIterable, Identifiable {
    case speaker = "🔊 四扬声器"
    case mic     = "🎙 AI 降噪麦"
    var id: String { rawValue }
}

/// 双麦阵列下混拾音模式（对应 HAL X1eMicMixMode）
enum MicMixMode: String, CaseIterable, Identifiable, Codable {
    case avg  = "avg"
    case ch0  = "ch0"
    case ch1  = "ch1"
    case diff = "diff"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .avg:  return "双麦平均"
        case .ch0:  return "仅左麦"
        case .ch1:  return "仅右麦"
        case .diff: return "差分反相"
        }
    }

    static func fromAny(_ raw: Any?) -> MicMixMode {
        if let s = raw as? String {
            switch s.lowercased() {
            case "ch0", "left":  return .ch0
            case "ch1", "right": return .ch1
            case "diff":         return .diff
            default:             return .avg
            }
        }
        if let n = raw as? NSNumber {
            switch n.intValue {
            case 1: return .ch0
            case 2: return .ch1
            case 3: return .diff
            default: return .avg
            }
        }
        return .avg
    }
}

/// 三档常用 AI 降噪麦场景预设
enum MicNoisePreset: String, CaseIterable, Identifiable {
    case light    = "light"
    case balanced = "balanced"
    case strong   = "strong"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light:    return "轻度自然"
        case .balanced: return "均衡会议"
        case .strong:   return "强力净噪"
        }
    }

    var subtitle: String {
        switch self {
        case .light:    return "60%"
        case .balanced: return "85%"
        case .strong:   return "100%"
        }
    }

    var strength: Double {
        switch self {
        case .light:    return 0.60
        case .balanced: return 0.85
        case .strong:   return 1.00
        }
    }

    var vadGate: Bool {
        switch self {
        case .light:    return false
        case .balanced: return false
        case .strong:   return true
        }
    }
}

/// 仿 SoundSource 音效预设分类
enum AudioPresetCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case cinemaRef = "影音"
    case musicStyle = "音乐"
    case custom = "我的"

    var id: String { rawValue }
}

/// 13 套仿 SoundSource 专业音效预设（全部基于 Yoga Slim 7x 实听校准：压柔高音 + 厚实低音底座）
enum AudioDspPreset: String, CaseIterable, Identifiable, Codable {
    case macbook = "macbook"
    case cinema = "cinema"
    case magicBoost = "magic-boost"
    case night = "night"
    case music = "music"
    case bassBoost = "bass-boost"
    case pop = "pop"
    case vocal = "vocal"
    case classical = "classical"
    case electronic = "electronic"
    case gaming = "gaming"
    case softTreble = "soft-treble"
    case bypass = "bypass"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .macbook:    return "MacBook 暖厚"
        case .cinema:     return "杜比影院"
        case .magicBoost: return "魔力增响"
        case .night:      return "深夜影院"
        case .music:      return "Hi-Fi 原声"
        case .bassBoost:  return "重低音"
        case .pop:        return "流行 Pop"
        case .vocal:      return "清澈人声"
        case .classical:  return "古典爵士"
        case .electronic: return "电音舞曲"
        case .gaming:     return "游戏辨位"
        case .softTreble: return "护耳柔高音"
        case .bypass:     return "原始直通"
        }
    }

    var subtitle: String {
        switch self {
        case .macbook:    return "温润高音 · 厚实下潜（推荐默认）"
        case .cinema:     return "宽环绕声场 · 深沉影院低频"
        case .magicBoost: return "仿 SoundSource 无损高响度"
        case .night:      return "压平爆炸动态 · 提亮轻声对白"
        case .music:      return "低压缩保动态 · 三频自然柔顺"
        case .bassBoost:  return "澎湃低频谐波 · 丝滑不刺耳"
        case .pop:        return "弹性鼓点 · 甜美抓耳人声"
        case .vocal:      return "突出人声磁性 · 播客会议神器"
        case .classical:  return "极低压缩大动态 · 厅堂木质温润"
        case .electronic: return "强劲底鼓脉冲 · 宽阔合成声场"
        case .gaming:     return "脚步细节增强 · 紧致爆炸低频"
        case .softTreble: return "深度柔化齿音 · 久听零疲劳"
        case .bypass:     return "关闭全部音效 · 1秒盲听对照"
        }
    }

    var symbolName: String {
        switch self {
        case .macbook:    return "laptopcomputer"
        case .cinema:     return "film.fill"
        case .magicBoost: return "bolt.fill"
        case .night:      return "moon.stars.fill"
        case .music:      return "music.note"
        case .bassBoost:  return "speaker.wave.3.fill"
        case .pop:        return "sparkles"
        case .vocal:      return "mic.fill"
        case .classical:  return "guitars.fill"
        case .electronic: return "waveform.path.ecg"
        case .gaming:     return "gamecontroller.fill"
        case .softTreble: return "ear.fill"
        case .bypass:     return "speaker.slash"
        }
    }

    var category: AudioPresetCategory {
        switch self {
        case .macbook, .cinema, .magicBoost, .night, .gaming, .softTreble, .bypass:
            return .cinemaRef
        case .music, .bassBoost, .pop, .vocal, .classical, .electronic:
            return .musicStyle
        }
    }

    /// 兼容旧名（balanced / loud / voice）到统一枚举的映射
    static func fromRawName(_ name: String) -> AudioDspPreset? {
        switch name.lowercased() {
        case "macbook", "balanced": return .macbook
        case "cinema": return .cinema
        case "magic-boost", "loud": return .magicBoost
        case "night": return .night
        case "music": return .music
        case "bass-boost": return .bassBoost
        case "pop": return .pop
        case "vocal", "voice": return .vocal
        case "classical": return .classical
        case "electronic": return .electronic
        case "gaming": return .gaming
        case "soft-treble": return .softTreble
        case "bypass": return .bypass
        default: return nil
        }
    }

    /// 返回与底层 C 引擎完全一致的默认调音参数，用于 UI 滑块精确回显
    var defaultConfig: AudioStudioConfig {
        var c = AudioStudioConfig()
        c.preset = rawValue
        c.bypass = (self == .bypass)
        switch self {
        case .macbook:
            c.stereoWidth = 1.24; c.bassHarmMix = 0.36; c.drcMakeupDb = 9.5; c.tweeterDrcMakeupDb = 5.2
            c.wooferHpfHz = 95; c.crossoverHz = 1900; c.wooferGainDb = 4.2; c.tweeterGainDb = -3.5
            c.geqDb = [2.0, 2.5, 1.8, 0.4, -0.6, 0.2, 0.6, 0.2, -0.8, -1.2]
        case .cinema:
            c.stereoWidth = 1.38; c.bassHarmMix = 0.40; c.drcMakeupDb = 10.5; c.tweeterDrcMakeupDb = 5.5
            c.wooferHpfHz = 94; c.crossoverHz = 1950; c.wooferGainDb = 4.5; c.tweeterGainDb = -3.5
            c.geqDb = [2.5, 3.0, 2.0, 0.5, -0.8, 0.6, 1.2, 0.4, -0.8, -1.5]
        case .magicBoost:
            c.stereoWidth = 1.28; c.bassHarmMix = 0.38; c.drcMakeupDb = 12.5; c.tweeterDrcMakeupDb = 7.5
            c.wooferHpfHz = 108; c.crossoverHz = 1900; c.wooferGainDb = 4.8; c.tweeterGainDb = -2.8
            c.geqDb = [1.5, 2.5, 2.0, 0.8, -0.5, 0.8, 1.2, 0.5, -0.8, -1.5]
        case .night:
            c.stereoWidth = 1.15; c.bassHarmMix = 0.28; c.drcMakeupDb = 10.5; c.tweeterDrcMakeupDb = 6.5
            c.wooferHpfHz = 112; c.crossoverHz = 1850; c.wooferGainDb = 2.8; c.tweeterGainDb = -3.8
            c.geqDb = [-2.0, 0.5, 1.0, 0.5, 0.0, 1.2, 1.8, 0.2, -1.5, -2.5]
        case .music:
            c.stereoWidth = 1.12; c.bassHarmMix = 0.20; c.drcMakeupDb = 5.8; c.tweeterDrcMakeupDb = 2.0
            c.wooferHpfHz = 95; c.crossoverHz = 1850; c.wooferGainDb = 3.2; c.tweeterGainDb = -3.8
            c.geqDb = [1.0, 1.5, 1.0, 0.2, -0.4, 0.0, 0.4, 0.5, 0.0, -0.6]
        case .bassBoost:
            c.stereoWidth = 1.25; c.bassHarmMix = 0.43; c.drcMakeupDb = 11.2; c.tweeterDrcMakeupDb = 4.5
            c.wooferHpfHz = 90; c.crossoverHz = 2000; c.wooferGainDb = 5.2; c.tweeterGainDb = -4.2
            c.geqDb = [4.0, 4.8, 3.2, 1.2, -0.8, 0.0, 0.4, 0.0, -0.8, -1.2]
        case .pop:
            c.stereoWidth = 1.26; c.bassHarmMix = 0.32; c.drcMakeupDb = 9.2; c.tweeterDrcMakeupDb = 5.2
            c.wooferHpfHz = 96; c.crossoverHz = 1900; c.wooferGainDb = 4.0; c.tweeterGainDb = -3.2
            c.geqDb = [1.5, 2.8, 2.0, 0.5, -0.8, 1.2, 1.8, 1.0, 0.2, -0.5]
        case .vocal:
            c.stereoWidth = 1.00; c.bassHarmMix = 0.0; c.loudnessEnable = false
            c.drcMakeupDb = 8.0; c.tweeterDrcMakeupDb = 6.2
            c.wooferHpfHz = 135; c.crossoverHz = 1800; c.wooferGainDb = 1.2; c.tweeterGainDb = -2.2
            c.geqDb = [-3.5, -2.5, -1.5, -1.0, 0.5, 2.2, 2.8, 1.2, -1.2, -2.5]
        case .classical:
            c.stereoWidth = 1.28; c.bassHarmMix = 0.16; c.drcMakeupDb = 4.5; c.tweeterDrcMakeupDb = 1.5
            c.wooferHpfHz = 92; c.crossoverHz = 1850; c.wooferGainDb = 3.4; c.tweeterGainDb = -3.6
            c.geqDb = [1.2, 1.8, 1.2, 0.6, 0.2, 0.0, 0.2, 0.8, 0.6, -0.4]
        case .electronic:
            c.stereoWidth = 1.40; c.bassHarmMix = 0.42; c.drcMakeupDb = 10.8; c.tweeterDrcMakeupDb = 5.4
            c.wooferHpfHz = 92; c.crossoverHz = 1950; c.wooferGainDb = 4.8; c.tweeterGainDb = -3.4
            c.geqDb = [3.5, 4.2, 2.5, 0.2, -1.2, 0.4, 1.2, 1.4, 0.5, -0.4]
        case .gaming:
            c.stereoWidth = 1.42; c.bassHarmMix = 0.30; c.drcMakeupDb = 9.8; c.tweeterDrcMakeupDb = 6.2
            c.wooferHpfHz = 100; c.crossoverHz = 1850; c.wooferGainDb = 3.8; c.tweeterGainDb = -2.6
            c.geqDb = [1.5, 2.2, 1.0, -0.5, -0.8, 0.8, 2.2, 2.5, 0.8, -1.0]
        case .softTreble:
            c.stereoWidth = 1.18; c.bassHarmMix = 0.34; c.drcMakeupDb = 9.5; c.tweeterDrcMakeupDb = 3.5
            c.wooferHpfHz = 95; c.crossoverHz = 2050; c.wooferGainDb = 4.4; c.tweeterGainDb = -5.2
            c.geqDb = [2.0, 2.5, 1.8, 0.8, 0.0, 0.2, -0.4, -1.8, -3.2, -4.5]
        case .bypass:
            c.stereoWidth = 1.00; c.bassHarmMix = 0.0; c.loudnessEnable = false
            c.drcMakeupDb = 0.0; c.tweeterDrcMakeupDb = 0.0
            c.wooferHpfHz = 120; c.crossoverHz = 1600; c.wooferGainDb = 0.0; c.tweeterGainDb = 0.0
            c.geqDb = Array(repeating: 0.0, count: 10)
        }
        return c
    }
}

/// 10 段图形均衡器频点标签
enum AudioGeqBands {
    static let labels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
}

/// 与 X1EAudio.driver JSON 完全对应的运行时音效配置
struct AudioStudioConfig: Equatable, Codable {
    var preset: String = AudioDspPreset.macbook.rawValue
    var bypass: Bool = false
    var channelMap: [Int] = [0, 1, 2, 3]
    var soloChannel: Int = -1
    var stereoWidth: Double = 1.24
    var bassHarmMix: Double = 0.36
    var loudnessEnable: Bool = true
    var drcMakeupDb: Double = 9.5
    var tweeterDrcMakeupDb: Double = 5.2
    var wooferHpfHz: Double = 95.0
    var crossoverHz: Double = 1900.0
    var wooferGainDb: Double = 4.2
    var tweeterGainDb: Double = -3.5
    var geqDb: [Double] = [2.0, 2.5, 1.8, 0.4, -0.6, 0.2, 0.6, 0.2, -0.8, -1.2]

    // V2.2 AI 降噪麦克风热调参数（写入同一份 dsp.json，向后兼容旧版驱动）
    var micNsEnable: Bool = true
    var micNsStrength: Double = 1.0
    var micGainDb: Double = 0.0
    var micVadGate: Bool = false
    var micMute: Bool = false
    var micMixMode: MicMixMode = .avg

    /// 切换扬声器预设时完整保留当前麦克风降噪与静音设置，做到扬声器与麦克风彻底解耦
    mutating func preserveMicSettings(from other: AudioStudioConfig) {
        micNsEnable = other.micNsEnable
        micNsStrength = other.micNsStrength
        micGainDb = other.micGainDb
        micVadGate = other.micVadGate
        micMute = other.micMute
        micMixMode = other.micMixMode
    }

    var activePreset: AudioDspPreset {
        AudioDspPreset.fromRawName(preset) ?? .macbook
    }

    /// 将直观的“魔力增响百分比 (0..100)”映射为双段 DRC 响度补偿，同时保持高音压柔平衡
    var magicBoostPercent: Double {
        let pct = ((drcMakeupDb - 2.0) / 11.5) * 100.0
        return min(100.0, max(0.0, pct))
    }

    mutating func setMagicBoostPercent(_ pct: Double) {
        let clamped = min(100.0, max(0.0, pct))
        let delta = (2.0 + (clamped / 100.0) * 11.5) - drcMakeupDb
        drcMakeupDb = min(14.0, max(-4.0, drcMakeupDb + delta))
        tweeterDrcMakeupDb = min(10.0, max(-4.0, tweeterDrcMakeupDb + delta * 0.72))
    }

    /// 解析任意旧版或新版 JSON（未显式出现的字段自动沿用对应 preset 基准值）
    static func parse(from data: Data) -> AudioStudioConfig? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let presetName = (obj["preset"] as? String) ?? AudioDspPreset.macbook.rawValue
        let basePreset = AudioDspPreset.fromRawName(presetName) ?? .macbook
        var cfg = basePreset.defaultConfig
        cfg.preset = basePreset.rawValue

        if let b = obj["bypass"] as? Bool { cfg.bypass = b }
        else if let bi = obj["bypass"] as? Int { cfg.bypass = (bi != 0) }
        if let cm = obj["channel_map"] as? [NSNumber], cm.count == 4 {
            cfg.channelMap = cm.map { min(3, max(0, $0.intValue)) }
        }
        if let sc = obj["solo_channel"] as? NSNumber {
            let v = sc.intValue
            cfg.soloChannel = (v >= -1 && v <= 3) ? v : -1
        }
        if let v = (obj["stereo_width"] as? NSNumber)?.doubleValue { cfg.stereoWidth = min(1.6, max(0.0, v)) }
        if let v = (obj["bass_harm_mix"] as? NSNumber)?.doubleValue { cfg.bassHarmMix = min(0.45, max(0.0, v)) }
        if let b = obj["loudness_enable"] as? Bool { cfg.loudnessEnable = b }
        else if let bi = obj["loudness_enable"] as? Int { cfg.loudnessEnable = (bi != 0) }
        if let v = (obj["drc_makeup_db"] as? NSNumber)?.doubleValue { cfg.drcMakeupDb = min(14.0, max(-6.0, v)) }
        if let v = (obj["tweeter_drc_makeup_db"] as? NSNumber)?.doubleValue {
            cfg.tweeterDrcMakeupDb = min(14.0, max(-6.0, v))
        } else if obj["drc_makeup_db"] != nil {
            cfg.tweeterDrcMakeupDb = max(-6.0, cfg.drcMakeupDb - 4.5)
        }
        if let v = (obj["woofer_hpf_hz"] as? NSNumber)?.doubleValue { cfg.wooferHpfHz = min(300.0, max(80.0, v)) }
        if let v = (obj["crossover_hz"] as? NSNumber)?.doubleValue { cfg.crossoverHz = min(4000.0, max(800.0, v)) }
        if let v = (obj["woofer_gain_db"] as? NSNumber)?.doubleValue { cfg.wooferGainDb = min(6.0, max(-18.0, v)) }
        if let v = (obj["tweeter_gain_db"] as? NSNumber)?.doubleValue { cfg.tweeterGainDb = min(3.0, max(-18.0, v)) }
        if let arr = obj["geq_db"] as? [NSNumber], !arr.isEmpty {
            var bands = Array(repeating: 0.0, count: 10)
            for i in 0..<min(10, arr.count) {
                bands[i] = min(12.0, max(-12.0, arr[i].doubleValue))
            }
            cfg.geqDb = bands
        }
        // 解析 V2.2 麦克风热调字段（缺失时安全保留默认值，向后兼容旧版 JSON）
        if let b = obj["mic_ns_enable"] as? Bool { cfg.micNsEnable = b }
        else if let bi = obj["mic_ns_enable"] as? Int { cfg.micNsEnable = (bi != 0) }
        if let v = (obj["mic_ns_strength"] as? NSNumber)?.doubleValue { cfg.micNsStrength = min(1.0, max(0.0, v)) }
        if let v = (obj["mic_gain_db"] as? NSNumber)?.doubleValue { cfg.micGainDb = min(18.0, max(-6.0, v)) }
        if let b = obj["mic_vad_gate"] as? Bool { cfg.micVadGate = b }
        else if let bi = obj["mic_vad_gate"] as? Int { cfg.micVadGate = (bi != 0) }
        if let b = obj["mic_mute"] as? Bool { cfg.micMute = b }
        else if let bi = obj["mic_mute"] as? Int { cfg.micMute = (bi != 0) }
        if let rawMix = obj["mic_mix_mode"] { cfg.micMixMode = MicMixMode.fromAny(rawMix) }
        return cfg
    }

    /// 序列化为与 C 端零堆解析器 100% 兼容的整洁 JSON
    func toDriverJsonData() -> Data? {
        func r1(_ v: Double) -> Double { (v * 10.0).rounded() / 10.0 }
        func r2(_ v: Double) -> Double { (v * 100.0).rounded() / 100.0 }
        let dict: [String: Any] = [
            "preset": preset,
            "bypass": bypass,
            "channel_map": channelMap,
            "solo_channel": soloChannel,
            "stereo_width": r2(stereoWidth),
            "bass_harm_mix": r2(bassHarmMix),
            "loudness_enable": loudnessEnable,
            "drc_makeup_db": r1(drcMakeupDb),
            "tweeter_drc_makeup_db": r1(tweeterDrcMakeupDb),
            "woofer_hpf_hz": r1(wooferHpfHz),
            "crossover_hz": r1(crossoverHz),
            "woofer_gain_db": r1(wooferGainDb),
            "tweeter_gain_db": r1(tweeterGainDb),
            "geq_db": geqDb.map { r1($0) },
            "mic_ns_enable": micNsEnable,
            "mic_ns_strength": r2(micNsStrength),
            "mic_gain_db": r1(micGainDb),
            "mic_vad_gate": micVadGate,
            "mic_mute": micMute,
            "mic_mix_mode": micMixMode.rawValue
        ]
        return try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
    }
}

/// 用户自定义的仿 SoundSource 音效预设
struct CustomAudioPreset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var config: AudioStudioConfig
}

/// 内核音频与 4 颗 WSA8845 功放硬件遥测状态
struct AudioHardwareStatus: Equatable {
    var available: Bool = false
    var out4ch: Bool = false
    var halClients: Int = 0
    var activeAmps: Int = 0
    var wooferPaDb: Double? = nil
    var tweeterPaDb: Double? = nil
    var rawStatus: String = ""

    /// 根据 WSA8845 反相寄存器码换算真实模拟 dB（0x0E=0.0dB, 每减1=+1.5dB）
    static func wsaCodeToDb(_ code: Int) -> Double {
        Double(14 - code) * 1.5
    }

    var paSummaryText: String {
        if let w = wooferPaDb, let t = tweeterPaDb {
            if abs(w - t) < 0.05 {
                return String(format: "功放 %+.1fdB", w)
            }
            return String(format: "低%+.1f/高%+.1fdB", w, t)
        }
        return "功放未知"
    }

    static func parse(rawStatus: String) -> AudioHardwareStatus {
        var st = AudioHardwareStatus()
        let trimmed = rawStatus.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return st }
        st.available = true
        st.rawStatus = trimmed

        for tok in trimmed.split(separator: " ") {
            if tok.hasPrefix("out4ch=") {
                st.out4ch = (tok.dropFirst(7) == "1")
            } else if tok.hasPrefix("hal=") {
                st.halClients = Int(tok.dropFirst(4)) ?? 0
            } else if tok.hasPrefix("pa=0x") {
                if let code = Int(tok.dropFirst(5), radix: 16) {
                    let db = wsaCodeToDb(code)
                    st.wooferPaDb = db
                    st.tweeterPaDb = db
                }
            } else if tok.hasPrefix("pa_w=0x") {
                let hexPart = tok.dropFirst(7).prefix { $0.isHexDigit }
                if let code = Int(hexPart, radix: 16) {
                    st.wooferPaDb = wsaCodeToDb(code)
                }
            } else if tok.hasPrefix("pa_t=0x") {
                let hexPart = tok.dropFirst(7).prefix { $0.isHexDigit }
                if let code = Int(hexPart, radix: 16) {
                    st.tweeterPaDb = wsaCodeToDb(code)
                }
            } else if tok.hasPrefix("amp=") {
                let parts = tok.dropFirst(4).split(separator: "/")
                st.activeAmps = parts.filter { $0.hasPrefix("80") }.count
            }
        }
        return st
    }
}

/// AI 降噪麦后台运行态快照（读取 `/Users/Shared/X1EAudio/mic_status.json`）
struct MicRuntimeStatus: Equatable {
    var active: Bool = false
    var vad: Double = 0.0
    var nrDb: Double = 0.0
    var blocks: UInt64 = 0
    var mixMode: MicMixMode = .avg

    static func parse(from data: Data) -> MicRuntimeStatus? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var s = MicRuntimeStatus()
        if let b = obj["active"] as? Bool { s.active = b }
        if let v = (obj["vad"] as? NSNumber)?.doubleValue { s.vad = min(1.0, max(0.0, v)) }
        if let v = (obj["nr_db"] as? NSNumber)?.doubleValue { s.nrDb = min(60.0, max(0.0, v)) }
        if let v = (obj["blocks"] as? NSNumber)?.uint64Value { s.blocks = v }
        if let m = obj["mix"] { s.mixMode = MicMixMode.fromAny(m) }
        return s
    }
}

/// macOS CoreAudio 默认麦克风设备探测与选中状态
struct MicInputDeviceState: Equatable {
    var defaultDeviceName: String = "未知输入设备"
    var defaultDeviceUID: String = ""
    var hasNoiseReducedDevice: Bool = false
    var hasRawDevice: Bool = false
    var isNoiseReducedSelected: Bool = false
    var isRawSelected: Bool = false
}

/// 音频 DSP 与 AI 降噪麦整体遥测快照
struct AudioDspTelemetry: Equatable {
    var isAvailable: Bool = false
    var config: AudioStudioConfig = AudioDspPreset.macbook.defaultConfig
    var hardware: AudioHardwareStatus = AudioHardwareStatus()
    var micStatus: MicRuntimeStatus = MicRuntimeStatus()
    var micDevice: MicInputDeviceState = MicInputDeviceState()
    var customPresets: [CustomAudioPreset] = []
    var activeConfigPath: String = AudioConfigStore.userConfigPath
}

/// 负责 0.15 秒免密码原子写入 `/Users/Shared/X1EAudio/dsp.json` 与自定义预设持久化
final class AudioConfigStore {
    static let shared = AudioConfigStore()
    static let userDirPath = "/Users/Shared/X1EAudio"
    static let userConfigPath = "/Users/Shared/X1EAudio/dsp.json"
    static let micStatusPath = "/Users/Shared/X1EAudio/mic_status.json"
    static let systemConfigPath = "/Library/Preferences/com.x1e.audio.dsp.json"

    private let fm = FileManager.default
    private var customPresetsURL: URL {
        let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSup.appendingPathComponent("X1EControlBar/audio_presets.json")
    }

    func loadConfig() -> (config: AudioStudioConfig, path: String, exists: Bool) {
        for path in [Self.userConfigPath, Self.systemConfigPath] {
            if let data = fm.contents(atPath: path), let cfg = AudioStudioConfig.parse(from: data) {
                return (cfg, path, true)
            }
        }
        return (AudioDspPreset.macbook.defaultConfig, Self.userConfigPath, false)
    }

    func loadMicStatus() -> MicRuntimeStatus {
        guard let data = fm.contents(atPath: Self.micStatusPath),
              let st = MicRuntimeStatus.parse(from: data) else {
            return MicRuntimeStatus()
        }
        return st
    }

    /// 免密码原子写入共享配置路径（HAL 驱动每 150 ms 无锁热加载）
    func saveConfig(_ config: AudioStudioConfig) throws {
        guard let data = config.toDriverJsonData() else {
            throw NSError(domain: "X1EAudioStudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "音效 JSON 序列化失败"])
        }
        let dirURL = URL(fileURLWithPath: Self.userDirPath, isDirectory: true)
        if !fm.fileExists(atPath: dirURL.path) {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o775])
        }
        let targetURL = URL(fileURLWithPath: Self.userConfigPath)
        let tmpURL = dirURL.appendingPathComponent(".dsp-\(UUID().uuidString).tmp")
        try data.write(to: tmpURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tmpURL.path)
        _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL, backupItemName: nil, options: [])
    }

    func loadCustomPresets() -> [CustomAudioPreset] {
        guard let data = try? Data(contentsOf: customPresetsURL),
              let list = try? JSONDecoder().decode([CustomAudioPreset].self, from: data) else {
            return []
        }
        return list
    }

    func saveCustomPresets(_ list: [CustomAudioPreset]) {
        let dir = customPresetsURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: customPresetsURL, options: .atomic)
        }
    }
}
