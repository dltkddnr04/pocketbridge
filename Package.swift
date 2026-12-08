// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PocketBridge",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "PocketProtocol", targets: ["PocketProtocol"]),
        .library(name: "PocketTransport", targets: ["PocketTransport"]),
        .library(name: "DeviceDiscovery", targets: ["DeviceDiscovery"]),
        .library(name: "PocketDevice", targets: ["PocketDevice"]),
        .library(name: "LiveView", targets: ["LiveView"]),
        .library(name: "VideoPipeline", targets: ["VideoPipeline"]),
        .library(name: "VirtualCamera", targets: ["VirtualCamera"]),
        .library(name: "CameraControl", targets: ["CameraControl"]),
        .executable(name: "PocketBridgeApp", targets: ["PocketBridgeApp"])
    ],
    targets: [
        .target(name: "PocketProtocol"),
        .target(
            name: "PocketTransport",
            dependencies: ["PocketProtocol"]
        ),
        .target(name: "DeviceDiscovery"),
        .target(
            name: "PocketDevice",
            dependencies: ["PocketProtocol", "PocketTransport"]
        ),
        .target(
            name: "LiveView",
            dependencies: ["PocketTransport"]
        ),
        .target(
            name: "VideoPipeline",
            dependencies: ["LiveView"]
        ),
        .target(
            name: "VirtualCamera",
            dependencies: ["VideoPipeline"]
        ),
        .target(name: "CameraControl"),
        .executableTarget(
            name: "PocketBridgeApp",
            dependencies: [
                "CameraControl",
                "DeviceDiscovery",
                "LiveView",
                "PocketDevice",
                "PocketProtocol",
                "PocketTransport",
                "VideoPipeline",
                "VirtualCamera"
            ]
        ),
        .testTarget(
            name: "PocketBridgeTests",
            dependencies: [
                "CameraControl",
                "DeviceDiscovery",
                "LiveView",
                "PocketDevice",
                "PocketProtocol",
                "PocketTransport",
                "VideoPipeline",
                "VirtualCamera"
            ]
        )
    ]
)
