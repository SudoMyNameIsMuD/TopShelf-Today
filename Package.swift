// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TopShelfTodayCore",
    platforms: [.macOS(.v13), .tvOS(.v17)],
    products: [
        .library(name: "CalendarCore", targets: ["CalendarCore"]),
        .library(name: "WeatherCore", targets: ["WeatherCore"]),
        .library(name: "DashboardCore", targets: ["DashboardCore"]),
    ],
    targets: [
        .target(name: "CalendarCore", path: "Calendar"),
        .target(name: "WeatherCore", path: "Weather"),
        .target(name: "DashboardCore", path: "Shared", exclude: ["ClockView.swift"]),
        .testTarget(name: "CalendarTests", dependencies: ["CalendarCore"], path: "Tests",
                    exclude: ["SnapshotTests.swift", "WeatherTests.swift"], sources: ["CalendarTests.swift"]),
        .testTarget(name: "WeatherTests", dependencies: ["WeatherCore"], path: "Tests",
                    exclude: ["SnapshotTests.swift", "CalendarTests.swift"], sources: ["WeatherTests.swift"]),
        .testTarget(name: "SnapshotTests", dependencies: ["DashboardCore"], path: "Tests",
                    exclude: ["CalendarTests.swift", "WeatherTests.swift"], sources: ["SnapshotTests.swift"]),
    ]
)
