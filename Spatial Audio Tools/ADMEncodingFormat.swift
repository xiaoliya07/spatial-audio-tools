import Foundation

/// 支持的全部 Dolby 编码格式
///
/// 每个格式对应一个 DEE 编码器可执行文件与一组参数约束。
/// 约束全部经实测标定（见各 case 注释与 README）。
enum ADMEncodingFormat: String, CaseIterable, Identifiable, Sendable {
    case dd               = "dd"               // Dolby Digital (AC-3)
    case ddp              = "ddp"              // Dolby Digital Plus (E-AC-3)
    case ddpJOC           = "ddpJOC"           // Dolby Digital Plus with Dolby Atmos (for online media)
    case ddpBluRay        = "ddpBluRay"        // Dolby Digital Plus with Dolby Atmos (Blu-ray)
    case trueHD           = "trueHD"           // Dolby TrueHD
    case trueHDAtmos      = "trueHDAtmos"      // Dolby TrueHD with Dolby Atmos
    case ac4ims           = "ac4ims"           // Dolby AC-4 IMS

    var id: String { rawValue }

    /// 显示名称
    var displayName: String {
        switch self {
        case .ddpJOC:      return "Dolby Digital Plus with Dolby Atmos (for online media)"
        case .dd:          return "Dolby Digital"
        case .ddp:         return "Dolby Digital Plus"
        case .ddpBluRay:   return "Dolby Digital Plus with Dolby Atmos (Blu-ray)"
        case .trueHD:      return "Dolby TrueHD"
        case .trueHDAtmos: return "Dolby TrueHD with Dolby Atmos"
        case .ac4ims:      return "Dolby AC-4 IMS"
        }
    }

    /// 副标题：说明用途
    var subtitle: String {
        switch self {
        case .ddpJOC:      return "E-AC-3 + Atmos 对象，7.1.4 / 9.1.6"
        case .dd:          return "AC-3，DVD / 广播，5.1 最高 640 kbps"
        case .ddp:         return "E-AC-3，流媒体，5.1 最高 1024 kbps"
        case .ddpBluRay:   return "Blu-ray Disc 规格，7.1 768–1664 kbps"
        case .trueHD:      return "MLP FBA 无损，2ch / 6ch / 8ch"
        case .trueHDAtmos: return "MLP FBA + Atmos 对象，需 ADM 母版"
        case .ac4ims:      return "沉浸式立体声，5.1 或 ADM 输入"
        }
    }

    /// 输出扩展名
    var fileExtension: String {
        switch self {
        case .ddpJOC:                        return "ec3"
        case .dd:                            return "ac3"
        case .ddp, .ddpBluRay:               return "ec3"
        case .trueHD, .trueHDAtmos:          return "mlp"
        case .ac4ims:                        return "ac4"
        }
    }

    /// 编码器可执行文件名
    var encoderBinary: String {
        switch self {
        case .ddpJOC:               return "dee_ddpjoc_encoder.exe"
        case .dd, .ddp, .ddpBluRay: return "dee_ddp_encoder.exe"
        case .trueHD, .trueHDAtmos: return "dee_dthd_encoder.exe"
        case .ac4ims:               return "dee_ac4ims_encoder.exe"
        }
    }

    /// 是否必须 ADM 母版输入
    var requiresADM: Bool {
        switch self {
        case .ddpJOC, .trueHDAtmos: return true
        default:                    return false
        }
    }

    /// 交织 WAV 输入时引擎使用的格式名
    /// JOC 用 cbi_wav，其余用 wav
    var wavInputFormat: String {
        self == .ddpJOC ? "cbi_wav" : "wav"
    }

    /// 是否支持 ADM 母版输入（非必须）
    var acceptsADM: Bool {
        switch self {
        case .ddpJOC, .trueHDAtmos, .ac4ims, .ddp, .ddpBluRay: return true
        default:                                               return false
        }
    }

    /// 可选码率（kbps）。空数组表示由引擎自动决定。
    ///
    /// 实测：
    /// - DD 5.1：224–640（96/128/192 被拒）
    /// - DDP 5.1：192–1024
    /// - DDP Blu-ray 7.1：768 / 1024 / 1280 / 1536 / 1664（448–640、896–1152 被拒）
    /// - TrueHD / AC-4 IMS：由引擎自动
    var dataRates: [Int] {
        switch self {
        case .ddpJOC:      return [384, 448, 576, 640, 768, 1024]
        case .dd:          return [224, 256, 320, 384, 448, 512, 576, 640]
        case .ddp:         return [192, 256, 320, 384, 448, 512, 640, 768, 1024]
        case .ddpBluRay:   return [768, 1024, 1280, 1536, 1664]
        case .trueHD, .trueHDAtmos: return []
        case .ac4ims:      return [64, 96, 128, 144, 256, 320]
        }
    }

    /// 默认码率
    var defaultDataRate: Int {
        switch self {
        case .ddpJOC:      return 768
        case .dd:          return 448
        case .ddp:         return 640
        case .ddpBluRay:   return 1024
        case .trueHD, .trueHDAtmos: return 0
        case .ac4ims:      return 128
        }
    }

    /// 是否支持 DRC 预设
    var supportsDRC: Bool {
        switch self {
        case .trueHD, .trueHDAtmos: return false
        default:                    return true
        }
    }
}
