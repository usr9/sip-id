// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SipID",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SipID", targets: ["SipID"])
    ],
    targets: [
        .executableTarget(
            name: "SipID",
            path: "Sources/SipID",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Vision"),
                .linkedFramework("QuartzCore")
            ]
        )
    ]
)
