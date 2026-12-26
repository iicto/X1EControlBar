import Foundation

/// 仿 SoundSource 音效模型、JSON 读写与 WSA8845 反相增益解析单元测试
@main
enum VerifyAudio {
    static func expect(_ cond: Bool, _ msg: String) {
        if !cond {
            fputs("[FAIL] \(msg)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        // 1. 验证 13 套预设名称与旧别名映射
        expect(AudioDspPreset.allCases.count == 13, "预设总数应为 13 套")
        expect(AudioDspPreset.fromRawName("balanced") == .macbook, "旧名 balanced 应兼容映射为 macbook")
        expect(AudioDspPreset.fromRawName("loud") == .magicBoost, "旧名 loud 应兼容映射为 magic-boost")
        expect(AudioDspPreset.fromRawName("voice") == .vocal, "旧名 voice 应兼容映射为 vocal")

        // 2. 验证 Yoga 实听校准底座（压柔高音、厚实低音、正确物理映射）
        let cinema = AudioDspPreset.cinema.defaultConfig
        expect(cinema.channelMap == [0, 1, 2, 3], "默认物理映射必须为 [0,1,2,3]")
        expect(cinema.tweeterGainDb <= -3.0, "cinema 高音增益必须压柔 (<= -3.0 dB)")
        expect(cinema.wooferGainDb >= 4.0, "cinema 低音增益必须饱满 (>= +4.0 dB)")
        expect(cinema.crossoverHz >= 1850.0, "cinema 分频点应上移以减少高音尖锐")
        expect(cinema.geqDb.count == 10, "10 段图形 EQ 长度必须为 10")

        // 3. 验证 JSON 往返序列化与恶意越界钳位
        var custom = AudioDspPreset.bassBoost.defaultConfig
        custom.geqDb[0] = 5.5
        custom.tweeterGainDb = -4.8
        let encoded = custom.toDriverJsonData()
        expect(encoded != nil, "JSON 序列化不应失败")
        let decoded = AudioStudioConfig.parse(from: encoded!)
        expect(decoded != nil, "JSON 反序列化不应失败")
        expect(decoded!.activePreset == .bassBoost, "往返解析 preset 应一致")
        expect(abs(decoded!.geqDb[0] - 5.5) < 0.05, "往返解析 32Hz EQ 应一致")
        expect(abs(decoded!.tweeterGainDb - (-4.8)) < 0.05, "往返解析高音柔化应一致")

        let wildJson = #"{"preset":"music","woofer_hpf_hz":10,"crossover_hz":50,"geq_db":[99,-99,1,2,3,4,5,6,7,8]}"#.data(using: .utf8)!
        let clamped = AudioStudioConfig.parse(from: wildJson)!
        expect(clamped.wooferHpfHz >= 80.0, "低音高通必须钳位 >= 80Hz")
        expect(clamped.crossoverHz >= 800.0, "分频点必须钳位 >= 800Hz")
        expect(clamped.geqDb[0] == 12.0 && clamped.geqDb[1] == -12.0, "GEQ 必须钳位在 [-12, +12]")

        // 4. 验证 WSA8845 反相硬件增益换算与双格式 debug.x1e_audio_status 解析
        expect(abs(AudioHardwareStatus.wsaCodeToDb(0x12) - (-6.0)) < 0.01, "0x12 必须换算为 -6.0 dB")
        expect(abs(AudioHardwareStatus.wsaCodeToDb(0x0E) - 0.0) < 0.01, "0x0E 必须换算为 0.0 dB")
        expect(abs(AudioHardwareStatus.wsaCodeToDb(0x0C) - 3.0) < 0.01, "0x0C 必须换算为 +3.0 dB")
        expect(abs(AudioHardwareStatus.wsaCodeToDb(0x08) - 9.0) < 0.01, "0x08 必须换算为 +9.0 dB")

        let v1Raw = "mode=3 st=70 hal=1 spkHw=1 out4ch=1 pa=0x12 amp=802f010f/802f020f/802f010f/802f020f diag=50000b0/50000b0/50000b0/50000b0"
        let s1 = AudioHardwareStatus.parse(rawStatus: v1Raw)
        expect(s1.available && s1.out4ch && s1.activeAmps == 4, "V1 状态解析应识别 4 颗功放与 out4ch=1")
        expect(s1.wooferPaDb == -6.0 && s1.tweeterPaDb == -6.0, "V1 pa=0x12 应解析为 -6.0 dB")

        let v2Raw = "mode=3 st=70 hal=1 spkHw=1 out4ch=1 pa_w=0x0c(+3.0dB) pa_t=0x0e(+0.0dB) amp=802f010f/802f020f/802f010f/802f020f"
        let s2 = AudioHardwareStatus.parse(rawStatus: v2Raw)
        expect(s2.wooferPaDb == 3.0 && s2.tweeterPaDb == 0.0, "V2 分控 pa_w/pa_t 应解析为低+3.0/高0.0 dB")

        // 5. 验证 V2.2 AI 降噪麦字段往返、向后兼容、越界钳位与运行态解析
        var micCfg = AudioDspPreset.macbook.defaultConfig
        micCfg.micNsEnable = true
        micCfg.micNsStrength = 0.85
        micCfg.micGainDb = 6.5
        micCfg.micVadGate = true
        micCfg.micMute = true
        micCfg.micMixMode = .diff
        let micData = micCfg.toDriverJsonData()!
        let micDecoded = AudioStudioConfig.parse(from: micData)!
        expect(micDecoded.micNsEnable == true, "mic_ns_enable 往返应一致")
        expect(abs(micDecoded.micNsStrength - 0.85) < 0.01, "mic_ns_strength 往返应一致")
        expect(abs(micDecoded.micGainDb - 6.5) < 0.05, "mic_gain_db 往返应一致")
        expect(micDecoded.micVadGate == true && micDecoded.micMute == true, "mic_vad_gate 与 mic_mute 往返应一致")
        expect(micDecoded.micMixMode == .diff, "mic_mix_mode 往返应一致")

        // 切换扬声器预设保留麦克风配置
        var switched = AudioDspPreset.cinema.defaultConfig
        switched.preserveMicSettings(from: micDecoded)
        expect(switched.activePreset == .cinema && switched.micMute == true && switched.micMixMode == .diff, "切扬声器预设应完整保留麦克风设置")

        // 越界钳位与旧版 JSON 缺省兼容
        let wildMic = #"{"preset":"music","mic_ns_strength":3.5,"mic_gain_db":99,"mic_mix_mode":"ch1"}"#.data(using: .utf8)!
        let micClamped = AudioStudioConfig.parse(from: wildMic)!
        expect(micClamped.micNsStrength == 1.0 && micClamped.micGainDb == 18.0 && micClamped.micMixMode == .ch1, "麦克风参数必须安全钳位")
        expect(clamped.micNsEnable == true && clamped.micNsStrength == 1.0 && clamped.micGainDb == 0.0 && clamped.micMute == false, "旧版 JSON 缺失 mic_* 时必须回落安全默认值")

        let stJson = #"{"active":true,"vad":0.82,"nr_db":29.6,"blocks":500,"mix":"ch0"}"#.data(using: .utf8)!
        let micSt = MicRuntimeStatus.parse(from: stJson)!
        expect(micSt.active && abs(micSt.vad - 0.82) < 0.01 && abs(micSt.nrDb - 29.6) < 0.1 && micSt.mixMode == .ch0, "MicRuntimeStatus 解析应准确")

        print("✅ [PASS] verify_audio: 13 套预设、10 段 EQ、AI 降噪麦往返钳位与 WSA8845 解析全部通过")
    }
}
