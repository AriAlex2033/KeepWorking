import Foundation

@main
enum CoolingProbe {
    static func main() {
        guard let smc = CoolingSMC() else { print("SMC unavailable"); return }
        let groups = [
            ["FNum","F0Mn","F0Mx","F0Ac","F0Tg","F0Md","F0md","F1Mn","F1Mx","F1Ac","F1Tg","F1Md","F1md","Ftst"],
            ["TCMz","TCMb","Tp01","Tp05","Tp09","Tp0D","Tp0V","Tp0Y","Tp0b","Tp0e","Te05","Te0S","Te09","Te0H"],
            ["Tg0G","Tg0H","Tg1U","Tg1k","Tg0K","Tg0L","Tg0d","Tg0e","Tg0j","Tg0k"]
        ]
        for group in groups {
            print(group.map { key in
                key + " " + (smc.number(key).map { String(format: "%.2f", $0) } ?? "-")
            }.joined(separator: ", "))
        }
    }
}
