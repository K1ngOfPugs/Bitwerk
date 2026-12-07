import SwiftUI
import VAGKit

@main
struct BitwerkApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var router = Router()

    init() {
        Theme.configureAppearance()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(router)
                .environmentObject(model.history)
                .environmentObject(model.labels)
                .environmentObject(model.garage)
                .environmentObject(model.ble)
                .preferredColorScheme(.dark)
        }
    }
}

enum AppTab: Hashable {
    case garage, tweaks, tools, history, settings
}

enum GarageRoute: Hashable {
    case unit(String)
    case faults(String)
    case coding(String)
    case liveData(String)
    case identifiers(String)
    case advanced(String)
    case obdDashboard
}

@MainActor
final class Router: ObservableObject {
    @Published var tab: AppTab = .garage
    @Published var garagePath: [GarageRoute] = []
    @Published var showConnect = false
}

/// Launch arguments used by CI to take screenshots in demo mode:
/// `-BWDemo mqb|pq  -BWRoute garage|connect|unit|faults|coding|review|live|identifiers|advanced|tweaks|tools|history|settings  -BWUnit 09`
enum LaunchAutomation {
    static func value(_ key: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var route: String? { value("-BWRoute") }

    @MainActor
    static func run(model: AppModel, router: Router) async {
        guard let demo = value("-BWDemo").flatMap(DemoProfile.init(rawValue:)) else { return }
        let route = self.route ?? "garage"
        if route == "connect" {
            router.showConnect = true
            return
        }
        await model.connectDemo(demo)
        if route == "empty" { return }
        await model.scanVehicle()
        let address = value("-BWUnit") ?? "09"
        let unit = model.units.first { $0.shortAddress == address } ?? model.units.first
        let engine = model.units.first { $0.shortAddress == "01" } ?? unit
        switch route {
        case "unit":
            if let unit { router.garagePath = [.unit(unit.id)] }
        case "faults":
            if let unit { router.garagePath = [.unit(unit.id), .faults(unit.id)] }
        case "coding", "review":
            if let unit { router.garagePath = [.unit(unit.id), .coding(unit.id)] }
        case "live":
            if let engine { router.garagePath = [.unit(engine.id), .liveData(engine.id)] }
        case "obd":
            router.garagePath = [.obdDashboard]
        case "identifiers":
            if let unit { router.garagePath = [.unit(unit.id), .identifiers(unit.id)] }
        case "advanced":
            if let unit { router.garagePath = [.unit(unit.id), .advanced(unit.id)] }
        case "tweaks":
            router.tab = .tweaks
        case "tools":
            router.tab = .tools
        case "history":
            if let bcm = model.units.first(where: { $0.shortAddress == "09" }), var coding = bcm.coding {
                coding.toggleBit(11, 2)
                _ = try? await model.applyCoding(coding, to: bcm.id, kind: .tweak, detail: "Daytime Running Lights (DRL) Active")
                coding.toggleBit(17, 3)
                _ = try? await model.applyCoding(coding, to: bcm.id, kind: .coding)
            }
            router.tab = .history
        case "settings":
            router.tab = .settings
        default:
            break
        }
    }
}
