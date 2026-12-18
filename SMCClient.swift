import Foundation

struct FanReading {
    var actual: Double
    var target: Double
    var minimum: Double
    var maximum: Double
    var mode: Int
}

struct TempReading {
    var key: String
    var celsius: Double
}

struct MachineSnapshot {
    var fans: [FanReading]
    var temps: [TempReading]
    var error: String?
}

enum SMCClient {
    private static let queue = DispatchQueue(label: "local.cppeng.fanmini.smc")

    static func snapshot() -> MachineSnapshot {
        queue.sync {
            guard smc_refresh() == 0 else {
                return MachineSnapshot(fans: [], temps: [], error: String(cString: smc_last_error()))
            }
            var fans: [FanReading] = []
            let fanCount = Int(smc_fan_count())
            if fanCount > 0 {
                for index in 0..<fanCount {
                    let i = Int32(index)
                    fans.append(FanReading(
                        actual: Double(smc_fan_actual(i)),
                        target: Double(smc_fan_target(i)),
                        minimum: Double(smc_fan_min(i)),
                        maximum: Double(smc_fan_max(i)),
                        mode: Int(smc_fan_mode(i))
                    ))
                }
            }
            var temps: [TempReading] = []
            let tempCount = Int(smc_temp_count())
            if tempCount > 0 {
                for index in 0..<tempCount {
                    let i = Int32(index)
                    guard let key = smc_temp_key(i) else { continue }
                    temps.append(TempReading(key: String(cString: key), celsius: Double(smc_temp_celsius(i))))
                }
            }
            return MachineSnapshot(fans: fans, temps: temps, error: nil)
        }
    }

    static func setManual(_ rpm: Int) -> Int32 {
        queue.sync { smc_set_manual(Int32(rpm)) }
    }

    static func setAuto() -> Int32 {
        queue.sync { smc_set_auto() }
    }

    static func lastError() -> String {
        queue.sync { String(cString: smc_last_error()) }
    }
}

enum FanCLI {
    static func run(_ args: [String]) -> Int32 {
        guard let command = args.first else { return usage() }
        switch command {
        case "dump":
            let snap = SMCClient.snapshot()
            if let error = snap.error {
                fputs(error + "\n", stderr)
                return 1
            }
            for (index, fan) in snap.fans.enumerated() {
                print(String(
                    format: "fan%d mode=%d actual=%.0f target=%.0f min=%.0f max=%.0f",
                    index, fan.mode, fan.actual, fan.target, fan.minimum, fan.maximum
                ))
            }
            let summary = TempSummary.make(from: snap.temps)
            print(String(
                format: "hot=%.1f performance=%.1f efficiency=%.1f gpu=%.1f skin=%.1f count=%d",
                summary.hot ?? -1,
                summary.performance ?? -1,
                summary.efficiency ?? -1,
                summary.gpu ?? -1,
                summary.skin ?? -1,
                snap.temps.count
            ))
            return 0
        case "set":
            guard args.count == 2, let rpm = Int(args[1]) else { return usage() }
            if geteuid() != 0 {
                fputs("需要管理员权限\n", stderr)
                return 2
            }
            let code = SMCClient.setManual(rpm)
            if code != 0 {
                fputs(SMCClient.lastError() + "\n", stderr)
                return code
            }
            print("ok manual \(rpm)")
            return 0
        case "auto":
            if geteuid() != 0 {
                fputs("需要管理员权限\n", stderr)
                return 2
            }
            let code = SMCClient.setAuto()
            if code != 0 {
                fputs(SMCClient.lastError() + "\n", stderr)
                return code
            }
            print("ok auto")
            return 0
        default:
            return usage()
        }
    }

    private static func usage() -> Int32 {
        fputs("usage: FanMini dump | set <rpm> | auto\n", stderr)
        return 2
    }
}

struct TempSummary {
    var hot: Double?
    var performance: Double?
    var efficiency: Double?
    var gpu: Double?
    var skin: Double?

    static func make(from temps: [TempReading]) -> TempSummary {
        func peak(_ include: (TempReading) -> Bool) -> Double? {
            temps.filter(include).map(\.celsius).max()
        }
        let chip = peak { reading in
            let key = reading.key
            return key.hasPrefix("Tp") || key.hasPrefix("Te") || key.hasPrefix("Tg") || key.hasPrefix("TC")
        }
        return TempSummary(
            hot: chip,
            performance: peak { $0.key.hasPrefix("Tp") },
            efficiency: peak { $0.key.hasPrefix("Te") },
            gpu: peak { $0.key.hasPrefix("Tg") },
            skin: peak { $0.key.hasPrefix("Ts") }
        )
    }
}

enum PrivilegedFan {
    enum Outcome {
        case ok(String)
        case cancelled
        case failed(String)
    }

    static func apply(auto: Bool, rpm: Int) -> Outcome {
        guard let executable = Bundle.main.executablePath else {
            return .failed("找不到程序本身")
        }
        let command = auto
            ? shellJoin([executable, "auto"])
            : shellJoin([executable, "set", String(rpm)])
        let prompt = auto
            ? "恢复风扇自动控制需要输入登录密码。"
            : "把风扇固定到 \(rpm) RPM 需要输入登录密码。"
        let source = "do shell script \(appleString(command)) with administrator privileges with prompt \(appleString(prompt))"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return .failed("无法打开密码对话框")
        }
        let errText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let outText = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus == 0 {
            return .ok(auto ? "已改回自动" : "已固定到 \(rpm) RPM")
        }
        if errText.contains("-128") || errText.contains("User canceled") || errText.contains("用户已取消") {
            return .cancelled
        }
        let detail = errText.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty {
            return .failed(outText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "调整失败" : outText)
        }
        return .failed(detail)
    }

    private static func shellJoin(_ parts: [String]) -> String {
        parts.map { part in
            "'" + part.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    private static func appleString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
