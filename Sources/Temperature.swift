import Foundation
import IOKit

// Read-only AppleSMC user client. Private ABI, so validate every response.
final class TemperatureReader {
    private var connection: io_connect_t = 0
    private var sensors: [UInt32] = []
    private var retryAfter: TimeInterval = 0

    deinit { disconnect() }

    private func disconnect() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        sensors.removeAll()
    }

    private func connect() -> Bool {
        var brand = [CChar](repeating: 0, count: 128)
        var size = brand.count
        guard sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0) == 0,
              String(cString: brand) == "Apple M5" else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return false }
        // M5 CPU keys (Stats, Modules/Sensors/values.swift). Probe once per connection.
        for suffix in "048CGKORUXadgjmpuy" {
            let key = ("Tp0" + String(suffix)).utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if let info = request(key, command: 9), info[7] == 4, info[8] == 0x666c7420 {
                sensors.append(key)
            }
        }
        return !sensors.isEmpty
    }

    private func request(_ key: UInt32, command: UInt8) -> [UInt32]? {
        // SMCKeyData: key @0, keyInfo @28, result @40, command @42, payload @48.
        var input = [UInt32](repeating: 0, count: 20)
        input[0] = key
        input[7] = command == 5 ? 4 : 0
        input[10] = UInt32(command) << 16
        var output = [UInt32](repeating: 0, count: 20)
        var size = 80
        let status = IOConnectCallStructMethod(connection, 2, &input, 80, &output, &size)
        guard status == KERN_SUCCESS, size == 80, output[10] & 255 == 0 else { return nil }
        return output
    }

    func hottestCore() -> Int? {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= retryAfter else { return nil }
        if connection != 0 || connect() {
            let temperatures = sensors.compactMap { key -> Float? in
                guard let response = request(key, command: 5) else { return nil }
                let degrees = Float(bitPattern: response[12])
                return (1...130).contains(degrees) ? degrees : nil
            }
            if let maximum = temperatures.max() { return Int(maximum.rounded()) }
        }
        disconnect()
        retryAfter = now + 30
        return nil
    }
}
