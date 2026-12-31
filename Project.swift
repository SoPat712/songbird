import ProjectDescription

let deploymentTargets: DeploymentTargets = .iOS("26.0")
let destinations: Destinations = [.iPhone, .iPad]
/// Modules without UI also build for macOS, so their tests run natively without a simulator.
let coreDestinations: Destinations = [.iPhone, .iPad, .mac]
let coreDeploymentTargets: DeploymentTargets = .multiplatform(iOS: "26.0", macOS: "26.0")
/// Pure modules the Watch app shares with the iPhone app, tested on macOS too.
let watchSharedDestinations: Destinations = [.iPhone, .iPad, .mac, .appleWatch]
let watchSharedDeploymentTargets: DeploymentTargets = .multiplatform(iOS: "26.0", macOS: "26.0", watchOS: "26.0")
/// The Watch app and its Smart Stack card share their own container on the Watch.
let watchAppGroupEntitlements: Entitlements = .dictionary([
    "com.apple.security.application-groups": .array([.string("group.me.joshpatra.songbird.watch")])
])
/// Shared container for the app, widgets and controls.
let appGroup = "group.me.joshpatra.songbird"
let appGroupEntitlements: Entitlements = .dictionary([
    "com.apple.security.application-groups": .array([.string(appGroup)])
])
/// The app's own: the shared container, Siri (which handles media requests in the app) and CarPlay audio.
let appEntitlements: Entitlements = .dictionary([
    "com.apple.security.application-groups": .array([.string(appGroup)]),
    "com.apple.developer.siri": .boolean(true),
    "com.apple.developer.carplay-audio": .boolean(true),
    // Karaoke's stem model: loading it can cross iOS's default per-app memory limit, and iOS then ends the app.
    "com.apple.developer.kernel.increased-memory-limit": .boolean(true),
    "com.apple.developer.kernel.extended-virtual-addressing": .boolean(true),
])
/// CarPlay: the car scene, and multiple scenes so it can run beside the phone's window. iPadOS reads the
/// `~ipad` manifest instead, so the iPad keeps one window and has no car scene.
let carPlayInfoPlist: [String: Plist.Value] = [
    "UIApplicationSceneManifest": [
        "UIApplicationSupportsMultipleScenes": true,
        "UISceneConfigurations": [
            "CPTemplateApplicationSceneSessionRoleApplication": [
                [
                    "UISceneClassName": "CPTemplateApplicationScene",
                    "UISceneConfigurationName": "CarPlay",
                    "UISceneDelegateClassName": "$(PRODUCT_MODULE_NAME).CarPlaySceneDelegate",
                ]
            ]
        ],
    ],
    "UIApplicationSceneManifest~ipad": [
        "UIApplicationSupportsMultipleScenes": false,
        "UISceneConfigurations": [:],
    ],
]
let swiftSettings: SettingsDictionary = [
    "SWIFT_VERSION": "6.0",
    "SWIFT_STRICT_CONCURRENCY": "complete",
    "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
    // One version for the app, its extensions and the Watch app, which the App Store requires to match. Each upload
    // needs a new build number: pass CURRENT_PROJECT_VERSION=<n> when archiving.
    "MARKETING_VERSION": "1.0.0",
    "CURRENT_PROJECT_VERSION": "1",
    // No signing team here: device builds pass DEVELOPMENT_TEAM (scripts/build-device.sh reads it from
    // SONGBIRD_DEVELOPMENT_TEAM), and Xcode asks for one when you run on a device. Simulator and Mac builds need none.
    "CODE_SIGN_STYLE": "Automatic",
    // macOS builds (engine tests) sign to run locally; no Mac provisioning needed.
    "CODE_SIGN_IDENTITY[sdk=macosx*]": "-",
]

/// A framework's privacy manifest. Apple reads one from each dynamic framework that calls an API needing a stated
/// reason (UserDefaults, file dates, uptime, disk space), so a module that starts using one needs this and an entry
/// in its `Resources/PrivacyInfo.xcprivacy`.
func privacyManifest(_ name: String) -> ResourceFileElements {
    ["Modules/\(name)/Resources/PrivacyInfo.xcprivacy"]
}

func module(
    _ name: String,
    destinations: Destinations = destinations,
    deploymentTargets: DeploymentTargets = deploymentTargets,
    dependencies: [TargetDependency] = [],
    resources: ResourceFileElements? = nil,
    settings: SettingsDictionary = [:]
) -> Target {
    .target(
        name: name,
        destinations: destinations,
        product: .framework,
        bundleId: "me.joshpatra.songbird.\(name.lowercased())",
        deploymentTargets: deploymentTargets,
        sources: ["Modules/\(name)/Sources/**"],
        resources: resources,
        dependencies: dependencies,
        settings: .settings(base: swiftSettings.merging(settings) { $1 })
    )
}

/// Generated API clients carry the specs' own deprecation markers; their warnings are noise.
let generatedClientSettings: SettingsDictionary = ["SWIFT_SUPPRESS_WARNINGS": "YES"]

let project = Project(
    name: "Songbird",
    options: .options(
        automaticSchemesOptions: .disabled,
        defaultKnownRegions: ["en"],
        developmentRegion: "en"
    ),
    settings: .settings(base: swiftSettings),
    targets: [
        .target(
            name: "Songbird",
            destinations: destinations,
            product: .app,
            bundleId: "me.joshpatra.songbird",
            deploymentTargets: deploymentTargets,
            infoPlist: .extendingDefault(
                with: [
                    "CFBundleDisplayName": "Songbird",
                    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                    "CFBundleURLTypes": [
                        [
                            "CFBundleURLName": "me.joshpatra.songbird",
                            "CFBundleURLSchemes": ["songbird"],
                        ]
                    ],
                    "UILaunchScreen": [:],
                    // ProMotion: without this, iPhone caps SwiftUI's frame-driven animations (lyrics, the
                    // scrubber, loading dots) at 60 Hz. iPad needs no key.
                    "CADisableMinimumFrameDurationOnPhone": true,
                    "UIBackgroundModes": ["audio"],
                    // The playing song's lyric on the Lock Screen and in the Dynamic Island (LyricsActivityBridge).
                    "NSSupportsLiveActivities": true,
                    "NSLocalNetworkUsageDescription":
                        "Songbird connects to music servers on your home network and finds Chromecast devices to play on.",
                    // Cast discovery uses the generic Bonjour service.
                    "NSBonjourServices": ["_googlecast._tcp"],
                    // Since iOS 17, ATS blocks plain HTTP to IP addresses; most home Jellyfin servers are
                    // http://<LAN IP>:8096. Keep arbitrary loads off: background downloads follow
                    // redirects without consulting the task delegate, and widget/lock-screen artwork
                    // still needs policy enforcement before the remote-HTTP override is safe.
                    "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
                    "ITSAppUsesNonExemptEncryption": false,
                    // Siri's media requests, handled in the app.
                    // Save Image in the share sheet of a lyrics picture; without it that ends the app.
                    "NSPhotoLibraryAddUsageDescription":
                        "Songbird saves the lyrics pictures you make to your photos.",
                    "NSSiriUsageDescription": "Siri can play your music, favorite songs and add them to playlists.",
                    "INIntentsSupported": ["INPlayMediaIntent", "INAddMediaIntent", "INUpdateMediaAffinityIntent"],
                    "INSupportedMediaCategories": ["INMediaCategoryMusic"],
                    "UISupportedInterfaceOrientations": [
                        "UIInterfaceOrientationPortrait",
                        "UIInterfaceOrientationLandscapeLeft",
                        "UIInterfaceOrientationLandscapeRight",
                    ],
                    "UISupportedInterfaceOrientations~ipad": [
                        "UIInterfaceOrientationPortrait",
                        "UIInterfaceOrientationPortraitUpsideDown",
                        "UIInterfaceOrientationLandscapeLeft",
                        "UIInterfaceOrientationLandscapeRight",
                    ],
                ].merging(carPlayInfoPlist) { $1 }),
            sources: ["App/Sources/**"],
            resources: ["App/Resources/**"],
            entitlements: appEntitlements,
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "DesignSystem"),
                .target(name: "Ambience"),
                .target(name: "Casting"),
                .target(name: "ServerKit"),
                .target(name: "Persistence"),
                .target(name: "PlaybackEngine"),
                .target(name: "Player"),
                .target(name: "LyricsKit"),
                .target(name: "CarPlayContent"),
                .target(name: "WatchLink"),
                .target(name: "SongbirdWidgets"),
                // Shipped inside the iPhone app, so a paired Watch installs it with the iPhone app.
                .target(name: "SongbirdWatch"),
            ],
            settings: .settings(base: swiftSettings)
        ),
        .target(
            name: "SongbirdWidgets",
            destinations: destinations,
            product: .appExtension,
            bundleId: "me.joshpatra.songbird.widgets",
            deploymentTargets: deploymentTargets,
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Songbird",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
            ]),
            sources: ["Extensions/Widgets/Sources/**"],
            resources: ["Extensions/Widgets/Resources/**"],
            entitlements: appGroupEntitlements,
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "DesignSystem"),
            ],
            settings: .settings(base: swiftSettings)
        ),
        module(
            "SongbirdModels", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            resources: privacyManifest("SongbirdModels")),
        // Built for the Mac too, where nothing of it is drawn: the unit tests of its covers, colors and shapes
        // run there with all the others.
        module(
            "DesignSystem", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels")
            ], resources: privacyManifest("DesignSystem")),
        // Artwork-driven visuals, kept in their own module so their licensing can differ later.
        module(
            "Ambience", dependencies: [.target(name: "DesignSystem"), .target(name: "SongbirdModels")],
            resources: privacyManifest("Ambience")),
        module(
            "Casting", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "Player"),
                .target(name: "ServerKit"),
                .target(name: "CastKit"),
                .target(name: "PlaybackEngine"),
            ]),
        module(
            "JellyfinAPI", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .external(name: "OpenAPIRuntime"),
                .external(name: "OpenAPIURLSession"),
                .external(name: "HTTPTypes"),
            ], settings: generatedClientSettings),
        module(
            "AllstarrAPI", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .external(name: "OpenAPIRuntime"),
                .external(name: "OpenAPIURLSession"),
                .external(name: "HTTPTypes"),
            ], settings: generatedClientSettings),
        // The Subsonic/OpenSubsonic client: SwiftSonic's MIT source, copied in (Modules/SubsonicAPI/README.md).
        module(
            "SubsonicAPI", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            settings: generatedClientSettings),
        module(
            "Persistence", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels"),
                .external(name: "GRDB"),
            ]),
        module(
            "PlaybackEngine", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels")
            ], resources: privacyManifest("PlaybackEngine")),
        module("LyricsKit", destinations: watchSharedDestinations, deploymentTargets: watchSharedDeploymentTargets),
        // The iPhone–Watch protocol: messages, state and the lyrics schedule, with no WatchConnectivity code.
        module("WatchLink", destinations: watchSharedDestinations, deploymentTargets: watchSharedDeploymentTargets),
        // The Watch app (phase 1: a remote for the iPhone), embedded in the iPhone app.
        .target(
            name: "SongbirdWatch",
            destinations: [.appleWatch],
            product: .app,
            bundleId: "me.joshpatra.songbird.watchkitapp",
            deploymentTargets: .watchOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Songbird",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "WKApplication": true,
                "WKCompanionAppBundleIdentifier": "me.joshpatra.songbird",
            ]),
            sources: ["Watch/Sources/**", "Watch/Shared/**"],
            resources: ["Watch/Resources/**"],
            entitlements: watchAppGroupEntitlements,
            dependencies: [
                .target(name: "WatchLink"),
                .target(name: "LyricsKit"),
                .target(name: "SongbirdWatchWidgets"),
            ],
            settings: .settings(base: swiftSettings)
        ),
        // The Smart Stack card (the song on the iPhone, with play/pause) and a watch face shortcut.
        .target(
            name: "SongbirdWatchWidgets",
            destinations: [.appleWatch],
            product: .appExtension,
            bundleId: "me.joshpatra.songbird.watchkitapp.widgets",
            deploymentTargets: .watchOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Songbird",
                "CFBundleShortVersionString": "$(MARKETING_VERSION)",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
            ]),
            sources: ["Watch/Widgets/**", "Watch/Shared/**"],
            entitlements: watchAppGroupEntitlements,
            settings: .settings(base: swiftSettings)
        ),
        // The car screen's tabs, sections, paging and playing row: plain logic without CarPlay, tested on the Mac.
        module(
            "CarPlayContent", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "PlaybackEngine"),
            ]),
        // Songbird's own Cast v2 sender: no Google code. Self-contained so it can be published separately.
        module("CastKit", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets),
        module(
            "Player", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "PlaybackEngine"),
                .target(name: "ServerKit"),
                .target(name: "Persistence"),
            ], resources: privacyManifest("Player")),
        module(
            "ServerKit", destinations: coreDestinations, deploymentTargets: coreDeploymentTargets,
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "JellyfinAPI"),
                .target(name: "SubsonicAPI"),
                .target(name: "AllstarrAPI"),
                .target(name: "Persistence"),
                .target(name: "PlaybackEngine"),
                .target(name: "LyricsKit"),
                .external(name: "OpenAPIRuntime"),
                .external(name: "OpenAPIURLSession"),
                .external(name: "HTTPTypes"),
            ], resources: privacyManifest("ServerKit")),
        .target(
            name: "SongbirdTests",
            destinations: [.mac],
            product: .unitTests,
            bundleId: "me.joshpatra.songbird.tests",
            deploymentTargets: .macOS("26.0"),
            sources: ["Tests/SongbirdTests/**"],
            dependencies: [
                .target(name: "SongbirdModels"),
                .target(name: "DesignSystem"),
                .target(name: "CastKit"),
                .target(name: "Casting"),
                .target(name: "ServerKit"),
                .target(name: "Persistence"),
                .target(name: "JellyfinAPI"),
                .target(name: "SubsonicAPI"),
                .target(name: "AllstarrAPI"),
                .target(name: "PlaybackEngine"),
                .target(name: "Player"),
                .target(name: "LyricsKit"),
                .target(name: "CarPlayContent"),
                .target(name: "WatchLink"),
            ],
            settings: .settings(base: swiftSettings)
        ),
        // Touches on a real iPhone or iPad, for gestures the simulator doesn't reproduce: scripts/phone-touch-test.sh
        .target(
            name: "SongbirdUITests",
            destinations: [.iPhone, .iPad],
            product: .uiTests,
            bundleId: "me.joshpatra.songbird.uitests",
            deploymentTargets: deploymentTargets,
            sources: ["Tests/SongbirdUITests/**"],
            dependencies: [.target(name: "Songbird")],
            settings: .settings(base: swiftSettings)
        ),
        .target(
            name: "PlaybackEngineTests",
            destinations: [.mac],
            product: .unitTests,
            bundleId: "me.joshpatra.songbird.playbackengine.tests",
            deploymentTargets: .macOS("26.0"),
            sources: ["Tests/PlaybackEngineTests/**"],
            dependencies: [.target(name: "PlaybackEngine"), .target(name: "SongbirdModels")],
            settings: .settings(base: swiftSettings)
        ),
    ],
    schemes: [
        .scheme(
            name: "Songbird",
            shared: true,
            buildAction: .buildAction(targets: ["Songbird"]),
            runAction: .runAction(executable: "Songbird")
        ),
        .scheme(
            name: "SongbirdWatch",
            shared: true,
            buildAction: .buildAction(targets: ["SongbirdWatch"]),
            runAction: .runAction(executable: "SongbirdWatch")
        ),
        .scheme(
            name: "PhoneTouchTests",
            shared: true,
            buildAction: .buildAction(targets: ["Songbird", "SongbirdUITests"]),
            testAction: .targets(["SongbirdUITests"])
        ),
        // Every unit test, run natively on macOS: scripts/test-mac.sh
        .scheme(
            name: "UnitTests",
            shared: true,
            buildAction: .buildAction(targets: ["SongbirdTests", "PlaybackEngineTests"]),
            testAction: .targets(["SongbirdTests", "PlaybackEngineTests"])
        ),
    ]
)
