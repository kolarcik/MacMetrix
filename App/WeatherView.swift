import SceneKit
import SwiftUI

/// Popover of the Digital Weather status item: an animated 3D landscape with a MacBook on a floating
/// island, the current weather and what it is made of.
struct WeatherDetailView: View {
    @EnvironmentObject var store: MonitorStore

    private var reading: WeatherReading { WeatherReading(history: store.history, current: store.current) }

    var body: some View {
        let r = reading
        VStack(alignment: .leading, spacing: 8) {
            header(r)
            WeatherSceneView(reading: r)
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            SectionHeader("Z čeho se počasí skládá")
            ingredient("Slunce · procesor", symbol: "sun.max.fill", color: .orange, value: r.heat,
                       text: Fmt.percent(r.cpu) + (r.cpuTemp.map { " · " + Fmt.temp($0) } ?? ""))
            ingredient("Mraky · paměť", symbol: "cloud.fill", color: .gray, value: r.clouds,
                       text: Fmt.percent(r.memTotal > 0 ? Double(r.memUsed) / Double(r.memTotal) : 0) + " · " + Fmt.gb(r.memUsed))
            ingredient("Déšť · disk", symbol: "drop.fill", color: .blue, value: r.rain, text: Fmt.rate(r.diskRate))
            ingredient("Vítr · síť", symbol: "wind", color: .teal, value: r.wind, text: Fmt.rate(r.netRate))
            Text("Průměr za posledních \(Int(WeatherReading.window)) s. Krajinou otočíš tažením myši.")
                .font(.caption).foregroundStyle(.secondary)
            Divider().padding(.top, 2)
            PopoverFooter()
        }
        .padding(12)
        .frame(width: 340)
    }

    private func header(_ r: WeatherReading) -> some View {
        HStack(spacing: 10) {
            Image(systemName: r.condition.symbol)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 30))
                .frame(width: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(r.condition.title).font(.headline)
                Text(r.condition.summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(r.label).font(.system(size: 26, weight: .light)).monospacedDigit()
        }
    }

    private func ingredient(_ title: LocalizedStringKey, symbol: String, color: Color, value: Double, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 18)
            Text(title).font(.callout).frame(width: 108, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule().fill(color.gradient).frame(width: max(3, g.size.width * value))
                }
            }
            .frame(height: 5)
            Text(text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: 92, alignment: .trailing)
        }
        .animation(.easeInOut(duration: 0.6), value: value)
    }
}

// MARK: - 3D scene

private struct WeatherSceneView: NSViewRepresentable {
    var reading: WeatherReading

    func makeCoordinator() -> WeatherScene { WeatherScene() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.delegate = context.coordinator
        view.isPlaying = true
        view.preferredFramesPerSecond = 30
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.minimumVerticalAngle = -5
        view.defaultCameraController.maximumVerticalAngle = 40
        view.backgroundColor = .clear
        context.coordinator.apply(reading, animated: false)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.apply(reading, animated: true)
    }
}

/// Builds the landscape from plain shapes and turns a `WeatherReading` into sun, clouds, rain, wind and lightning.
final class WeatherScene: NSObject, SCNSceneRendererDelegate {
    let scene = SCNScene()
    let camera = SCNNode()

    private let island = SCNNode()
    private let sun = SCNNode()
    private let sunHalo = SCNNode()
    private let sunLight = SCNNode()
    private let ambient = SCNNode()
    private let flashLight = SCNNode()
    private let display = SCNMaterial()
    private var clouds: [SCNNode] = []
    private var cloudMaterial = SCNMaterial()
    private var trees: [SCNNode] = []
    private let rain = SCNParticleSystem()
    private let bolt = SCNNode()
    /// The grass, which stops the raindrops.
    private var ground: SCNNode?

    private let floater = SCNNode()
    private let steam = SCNParticleSystem()

    /// What the render thread eases the scene toward. Written on the main thread, read every frame.
    private struct Targets {
        var wind = 0.0
        var heat = 0.0
        var storm = false
        var sky = SIMD3<Double>(0.42, 0.68, 0.95)
        var cloudsShown = 0
    }
    private let lock = NSLock()
    private var targets = Targets()

    // Render thread only.
    private var sky = SIMD3<Double>(0.42, 0.68, 0.95)
    private var cloudVisibility: [Double] = []
    private var nextFlash: TimeInterval = 0
    private var flashUntil: TimeInterval = 0
    private var lastTime: TimeInterval?
    private var hasRendered = false

    private var current: WeatherReading?

    private static let cloudCount = 7
    private static let cloudSpan: Float = 3.6

    override init() {
        super.init()
        build()
    }

    // MARK: Building

    private func build() {
        let cam = SCNCamera()
        cam.fieldOfView = 38
        cam.wantsHDR = false
        camera.camera = cam
        camera.position = SCNVector3(0, 2.3, 7.2)
        camera.look(at: SCNVector3(0, 0.9, 0))
        scene.rootNode.addChildNode(camera)

        // Lights: the sun's directional light, a soft ambient fill, and a flash for lightning.
        let sl = SCNLight()
        sl.type = .directional
        sl.castsShadow = true
        sl.shadowMode = .forward
        sl.shadowMapSize = CGSize(width: 1024, height: 1024)
        sl.shadowSampleCount = 8
        sl.shadowRadius = 4
        sl.shadowColor = NSColor.black.withAlphaComponent(0.35)
        sunLight.light = sl
        sunLight.eulerAngles = SCNVector3(-0.9, -0.6, 0)
        scene.rootNode.addChildNode(sunLight)

        let al = SCNLight()
        al.type = .ambient
        ambient.light = al
        scene.rootNode.addChildNode(ambient)

        let fl = SCNLight()
        fl.type = .omni
        fl.color = NSColor(srgbRed: 0.8, green: 0.85, blue: 1, alpha: 1)
        fl.intensity = 0
        flashLight.light = fl
        flashLight.position = SCNVector3(0, 3, 1)
        scene.rootNode.addChildNode(flashLight)

        buildIsland()
        buildMacBook()
        buildTrees()
        buildSun()
        buildClouds()
        buildRain()
        buildBolt()

        // The island turns slowly and bobs up and down, like it floats.
        island.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 90)))
        let up = SCNAction.moveBy(x: 0, y: 0.07, z: 0, duration: 2.8)
        up.timingMode = .easeInEaseOut
        floater.runAction(.repeatForever(.sequence([up, up.reversed()])))
        floater.addChildNode(island)
        scene.rootNode.addChildNode(floater)
    }

    private static func material(_ color: NSColor, roughness: CGFloat = 0.8, metalness: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = roughness
        m.metalness.contents = metalness
        return m
    }

    private func buildIsland() {
        let grass = SCNCylinder(radius: 2.1, height: 0.22)
        grass.radialSegmentCount = 64
        grass.materials = [Self.material(NSColor(srgbRed: 0.36, green: 0.66, blue: 0.32, alpha: 1))]
        let top = SCNNode(geometry: grass)
        island.addChildNode(top)
        ground = top

        let soil = SCNCone(topRadius: 2.08, bottomRadius: 0.25, height: 1.5)
        soil.radialSegmentCount = 48
        soil.materials = [Self.material(NSColor(srgbRed: 0.45, green: 0.32, blue: 0.22, alpha: 1))]
        let rock = SCNNode(geometry: soil)
        rock.position = SCNVector3(0, -0.86, 0)
        island.addChildNode(rock)

        // A few stones on the grass.
        for (x, z, r) in [(1.3, 0.9, 0.12), (-1.5, 0.4, 0.09), (0.7, -1.4, 0.1)] as [(CGFloat, CGFloat, CGFloat)] {
            let s = SCNNode(geometry: SCNSphere(radius: r))
            s.geometry?.materials = [Self.material(.gray)]
            s.position = SCNVector3(x, 0.11, z)
            s.scale = SCNVector3(1.3, 0.7, 1)
            island.addChildNode(s)
        }
    }

    private func buildMacBook() {
        let mac = SCNNode()
        let aluminium = Self.material(NSColor(srgbRed: 0.78, green: 0.79, blue: 0.81, alpha: 1), roughness: 0.35, metalness: 0.8)

        let base = SCNNode(geometry: SCNBox(width: 1.1, height: 0.05, length: 0.76, chamferRadius: 0.025))
        base.geometry?.materials = [aluminium]
        base.position = SCNVector3(0, 0.025, 0)
        mac.addChildNode(base)

        let keyboard = SCNNode(geometry: SCNBox(width: 0.92, height: 0.004, length: 0.34, chamferRadius: 0.01))
        keyboard.geometry?.materials = [Self.material(NSColor(white: 0.15, alpha: 1))]
        keyboard.position = SCNVector3(0, 0.051, -0.08)
        mac.addChildNode(keyboard)

        // The lid turns around its hinge at the back edge of the base.
        let hinge = SCNNode()
        hinge.position = SCNVector3(0, 0.05, -0.38)
        hinge.eulerAngles = SCNVector3(-0.28, 0, 0)
        mac.addChildNode(hinge)
        let lid = SCNNode(geometry: SCNBox(width: 1.1, height: 0.72, length: 0.03, chamferRadius: 0.02))
        lid.geometry?.materials = [aluminium]
        lid.position = SCNVector3(0, 0.36, -0.015)
        hinge.addChildNode(lid)

        display.lightingModel = .constant
        display.diffuse.contents = NSColor.black
        display.emission.contents = NSColor.systemBlue
        let screen = SCNNode(geometry: SCNPlane(width: 1.0, height: 0.62))
        screen.geometry?.materials = [display]
        screen.position = SCNVector3(0, 0.37, 0.002)
        hinge.addChildNode(screen)

        // Steam rising from a hot MacBook.
        steam.particleImage = Self.puffImage
        steam.birthRate = 0
        steam.particleLifeSpan = 1.8
        steam.particleLifeSpanVariation = 0.4
        steam.emitterShape = SCNBox(width: 0.8, height: 0.01, length: 0.3, chamferRadius: 0)
        steam.birthLocation = .volume
        steam.emittingDirection = SCNVector3(0, 1, 0)
        steam.spreadingAngle = 14
        steam.particleVelocity = 0.38
        steam.particleVelocityVariation = 0.12
        steam.particleSize = 0.16
        steam.particleSizeVariation = 0.06
        steam.particleColor = NSColor(white: 1, alpha: 0.32)
        steam.blendMode = .alpha
        steam.isLightingEnabled = false
        steam.propertyControllers = [
            .opacity: SCNParticlePropertyController(animation: {
                let fade = CAKeyframeAnimation()
                fade.values = [0, 1, 0]
                fade.keyTimes = [0, 0.2, 1]
                return fade
            }()),
        ]
        let vent = SCNNode()
        vent.position = SCNVector3(0, 0.08, -0.05)
        vent.addParticleSystem(steam)
        mac.addChildNode(vent)

        mac.position = SCNVector3(0, 0.11, 0.35)
        mac.eulerAngles = SCNVector3(0, -0.25, 0)
        island.addChildNode(mac)
    }

    private func buildTrees() {
        let trunkMat = Self.material(NSColor(srgbRed: 0.42, green: 0.28, blue: 0.18, alpha: 1))
        let crownMat = Self.material(NSColor(srgbRed: 0.18, green: 0.48, blue: 0.26, alpha: 1))
        let spots: [(CGFloat, CGFloat, CGFloat)] = [(-1.35, -0.75, 1.0), (-0.75, -1.45, 0.8), (1.45, -0.55, 0.9),
                                                    (1.0, -1.35, 1.15), (-1.6, 0.6, 0.7)]
        for (x, z, s) in spots {
            // Pivot at the foot of the trunk, so swaying bends the tree from the ground.
            let tree = SCNNode()
            tree.position = SCNVector3(x, 0.11, z)
            tree.scale = SCNVector3(s, s, s)
            let trunk = SCNNode(geometry: SCNCylinder(radius: 0.06, height: 0.4))
            trunk.geometry?.materials = [trunkMat]
            trunk.position = SCNVector3(0, 0.2, 0)
            tree.addChildNode(trunk)
            for (i, (r, h)) in [(0.34, 0.55), (0.27, 0.45), (0.19, 0.38)].enumerated() {
                let crown = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: r, height: h))
                crown.geometry?.materials = [crownMat]
                crown.position = SCNVector3(0, 0.55 + CGFloat(i) * 0.24, 0)
                tree.addChildNode(crown)
            }
            island.addChildNode(tree)
            trees.append(tree)
        }
    }

    private func buildSun() {
        let core = SCNSphere(radius: 0.42)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor.systemYellow
        core.materials = [m]
        sun.geometry = core
        sun.position = SCNVector3(-2.3, 2.8, -2.5)

        let plane = SCNPlane(width: 2.4, height: 2.4)
        let hm = SCNMaterial()
        hm.lightingModel = .constant
        hm.diffuse.contents = Self.haloImage
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        plane.materials = [hm]
        sunHalo.geometry = plane
        sunHalo.constraints = [SCNBillboardConstraint()]
        sun.addChildNode(sunHalo)
        scene.rootNode.addChildNode(sun)
    }

    private func buildClouds() {
        cloudMaterial = Self.material(.white, roughness: 1)
        cloudMaterial.transparency = 1
        let puffs: [(Float, Float, Float, CGFloat)] = [(0, 0, 0, 0.34), (0.32, -0.04, 0.05, 0.26), (-0.3, -0.06, 0, 0.25),
                                                       (0.12, 0.17, -0.04, 0.24), (-0.14, 0.1, 0.12, 0.2)]
        for i in 0..<Self.cloudCount {
            let cloud = SCNNode()
            for (x, y, z, r) in puffs {
                let p = SCNNode(geometry: SCNSphere(radius: r))
                p.geometry?.materials = [cloudMaterial]
                p.position = SCNVector3(x, y, z)
                cloud.addChildNode(p)
            }
            let t = Float(i) / Float(Self.cloudCount)
            cloud.position = SCNVector3(-Self.cloudSpan + 2 * Self.cloudSpan * t, 2.4 + 0.25 * sin(Float(i) * 2.1),
                                        -0.9 + 1.6 * Float((i * 3) % Self.cloudCount) / Float(Self.cloudCount))
            let s = 0.8 + 0.35 * Float((i * 5) % 3)
            cloud.scale = SCNVector3(s, s * 0.85, s)
            cloud.opacity = 0
            scene.rootNode.addChildNode(cloud)
            clouds.append(cloud)
        }
    }

    private func buildRain() {
        rain.particleImage = Self.dropImage
        rain.birthRate = 0
        rain.particleLifeSpan = 0.9
        rain.particleLifeSpanVariation = 0.1
        rain.emitterShape = SCNBox(width: 4.2, height: 0.05, length: 2.6, chamferRadius: 0)
        rain.birthLocation = .volume
        rain.emittingDirection = SCNVector3(0, -1, 0)
        rain.spreadingAngle = 3
        rain.particleVelocity = 5
        rain.particleVelocityVariation = 0.8
        rain.particleSize = 0.012
        rain.stretchFactor = 0.07
        rain.particleColor = NSColor(srgbRed: 0.78, green: 0.86, blue: 1, alpha: 0.6)
        rain.particleDiesOnCollision = true
        rain.blendMode = .alpha
        rain.isLightingEnabled = false
        let emitter = SCNNode()
        emitter.position = SCNVector3(0, 2.2, 0)
        emitter.addParticleSystem(rain)
        rain.colliderNodes = ground.map { [$0] }
        scene.rootNode.addChildNode(emitter)
    }

    private func buildBolt() {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(srgbRed: 0.9, green: 0.93, blue: 1, alpha: 1)
        let glowMaterial = SCNMaterial()
        glowMaterial.lightingModel = .constant
        glowMaterial.diffuse.contents = NSColor(srgbRed: 0.6, green: 0.7, blue: 1, alpha: 0.35)
        glowMaterial.blendMode = .add
        glowMaterial.writesToDepthBuffer = false
        let points: [SCNVector3] = [SCNVector3(0, 2.3, 0), SCNVector3(0.18, 1.8, 0), SCNVector3(-0.08, 1.45, 0),
                                    SCNVector3(0.15, 0.95, 0), SCNVector3(-0.05, 0.55, 0), SCNVector3(0.06, 0.15, 0)]
        for (a, b) in zip(points, points.dropFirst()) {
            let d = SCNVector3(b.x - a.x, b.y - a.y, b.z - a.z)
            let length = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            let seg = SCNNode(geometry: SCNCylinder(radius: 0.022, height: length))
            seg.geometry?.materials = [m]
            let glow = SCNNode(geometry: SCNCylinder(radius: 0.075, height: length))
            glow.geometry?.materials = [glowMaterial]
            seg.addChildNode(glow)
            seg.position = SCNVector3((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2)
            // Cylinders stand along y; tilt each one onto its segment.
            seg.eulerAngles = SCNVector3(0, 0, -atan2(d.x, d.y))
            bolt.addChildNode(seg)
        }
        bolt.opacity = 0
        scene.rootNode.addChildNode(bolt)
    }

    // MARK: Weather

    func apply(_ r: WeatherReading, animated: Bool) {
        guard r != current else { return }
        let previous = current
        current = r
        let condition = r.condition

        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 1.2 : 0

        // Sky: blue when clear, warmer with heat, grey with clouds, dark in a storm. Eased in per frame.
        let gloom = min(1, r.clouds * 0.7 + r.rain * 0.5 + (condition == .storm ? 0.4 : 0))
        var skyColor = Self.mix(NSColor(srgbRed: 0.42, green: 0.68, blue: 0.95, alpha: 1),
                                NSColor(srgbRed: 0.99, green: 0.76, blue: 0.48, alpha: 1), max(0, r.heat - 0.4) / 0.6 * 0.85)
        skyColor = Self.mix(skyColor, NSColor(srgbRed: 0.52, green: 0.56, blue: 0.62, alpha: 1), gloom)
        if condition == .storm { skyColor = Self.mix(skyColor, NSColor(srgbRed: 0.16, green: 0.18, blue: 0.26, alpha: 1), 0.7) }

        // Sun: bigger, oranger and brighter with CPU load; hidden behind heavy clouds.
        let heat = CGFloat(r.heat)
        let sunColor = Self.mix(.systemYellow, NSColor(srgbRed: 1, green: 0.35, blue: 0.12, alpha: 1), r.heat)
        sun.geometry?.firstMaterial?.diffuse.contents = sunColor
        sun.opacity = CGFloat(1 - gloom * 0.75)
        let s = 0.8 + heat * 0.6
        sun.scale = SCNVector3(s, s, s)
        sunHalo.geometry?.firstMaterial?.multiply.contents = sunColor
        sunLight.light?.color = Self.mix(.white, NSColor(srgbRed: 1, green: 0.78, blue: 0.55, alpha: 1), r.heat)
        sunLight.light?.intensity = 1300 * (1 - gloom * 0.7)
        ambient.light?.intensity = 420 * (1 - gloom * 0.45)

        // Clouds: more and darker with memory use, darker still with rain. They fade in and out per frame.
        // Rain needs clouds to fall from, so rain brings its own clouds even with little memory in use.
        let memoryClouds = Int((r.clouds * Double(Self.cloudCount)).rounded(.up)) + (r.heat > 0.4 ? 1 : 0)
        let rainClouds = r.rain > 0.2 ? 3 + Int((r.rain * 4).rounded()) : 0
        let shown = min(max(memoryClouds, rainClouds), Self.cloudCount)
        cloudMaterial.diffuse.contents = Self.mix(.white, NSColor(srgbRed: 0.35, green: 0.37, blue: 0.42, alpha: 1),
                                                  min(1, r.clouds * 0.5 + r.rain * 0.6 + (condition == .storm ? 0.3 : 0)))

        // MacBook screen: cool blue when idle, through violet to hot red under load.
        display.emission.contents = Self.mix(NSColor(srgbRed: 0.25, green: 0.55, blue: 1, alpha: 1),
                                             NSColor(srgbRed: 1, green: 0.3, blue: 0.2, alpha: 1), r.heat)
        SCNTransaction.commit()

        // Rain from the disk, slanting in the wind; steam from a hot CPU.
        rain.birthRate = CGFloat(r.rain * r.rain) * 1400
        rain.particleVelocity = 4 + CGFloat(r.rain) * 3
        rain.emittingDirection = SCNVector3(CGFloat(r.wind) * 0.45, -1, 0)
        steam.birthRate = CGFloat(max(0, r.heat - 0.55) / 0.45) * 28

        // Sun pulses faster when the CPU works hard.
        if previous.map({ abs($0.heat - r.heat) > 0.05 }) ?? true {
            sunHalo.removeAction(forKey: "pulse")
            let period = 3.0 - 2.2 * r.heat
            let grow = SCNAction.scale(to: 1 + heat * 0.35, duration: period / 2)
            grow.timingMode = .easeInEaseOut
            let shrink = SCNAction.scale(to: 1, duration: period / 2)
            shrink.timingMode = .easeInEaseOut
            sunHalo.runAction(.repeatForever(.sequence([grow, shrink])), forKey: "pulse")
        }

        // Trees sway with the wind.
        if previous.map({ abs($0.wind - r.wind) > 0.05 }) ?? true {
            for (i, t) in trees.enumerated() {
                t.removeAction(forKey: "sway")
                let amp = CGFloat(0.015 + r.wind * 0.16)
                let period = 2.4 - r.wind * 1.2 + Double(i) * 0.13
                let a = SCNAction.rotateTo(x: 0, y: 0, z: amp, duration: period / 2, usesShortestUnitArc: true)
                a.timingMode = .easeInEaseOut
                let b = SCNAction.rotateTo(x: 0, y: 0, z: -amp * 0.6, duration: period / 2, usesShortestUnitArc: true)
                b.timingMode = .easeInEaseOut
                t.runAction(.repeatForever(.sequence([a, b])), forKey: "sway")
            }
        }

        let rgb = skyColor.usingColorSpace(.sRGB) ?? skyColor
        lock.lock()
        targets = Targets(wind: r.wind, heat: r.heat, storm: condition == .storm,
                          sky: SIMD3(Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent)),
                          cloudsShown: shown)
        lock.unlock()
        if !animated { scene.background.contents = skyColor }
    }

    // MARK: Per frame (render thread)

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        lock.lock()
        let t = targets
        lock.unlock()
        let dt = min(time - (lastTime ?? time), 0.1)
        lastTime = time
        // The first frame jumps straight to the targets; after that everything eases (time constant ~0.7 s).
        let ease = hasRendered ? 1 - exp(-dt * 1.4) : 1
        hasRendered = true

        // Sky, with a white-blue flash while lightning strikes.
        sky += (t.sky - sky) * ease
        var shown = sky
        if time < flashUntil { shown = shown * 0.4 + SIMD3(0.75, 0.8, 0.95) * 0.6 }
        scene.background.contents = NSColor(srgbRed: shown.x, green: shown.y, blue: shown.z, alpha: 1)

        // Clouds drift with the wind, fade in or out as memory use changes, and fade at the edges
        // instead of jumping back to the other side.
        if cloudVisibility.count != clouds.count { cloudVisibility = Array(repeating: 0, count: clouds.count) }
        let speed = 0.08 + t.wind * 1.4
        let edge = Double(Self.cloudSpan) + 0.8
        for (i, c) in clouds.enumerated() {
            var p = c.position
            p.x += CGFloat(speed * dt)
            if p.x > edge { p.x = -edge }
            c.position = p
            cloudVisibility[i] += ((i < t.cloudsShown ? 1 : 0) - cloudVisibility[i]) * ease
            let fade = min(1, (edge - abs(Double(p.x))) / 1.2)
            c.opacity = CGFloat(0.95 * cloudVisibility[i] * max(0, fade))
        }

        // The MacBook's screen breathes faster and harder the busier the CPU.
        display.emission.intensity = CGFloat(0.85 + 0.15 * t.heat * sin(time * (1.5 + 7 * t.heat)))

        // Lightning every few seconds in a storm.
        guard t.storm else {
            nextFlash = 0
            return
        }
        if nextFlash == 0 { nextFlash = time + 1 }
        if time >= nextFlash {
            nextFlash = time + Double.random(in: 1.5...4.5)
            flashUntil = time + 0.12
            flash()
        }
    }

    private func flash() {
        bolt.position = SCNVector3(CGFloat.random(in: -1.6...1.6), 0.1, CGFloat.random(in: -0.8...0.4))
        bolt.eulerAngles = SCNVector3(0, CGFloat.random(in: 0...(.pi)), 0)
        let on = SCNAction.fadeOpacity(to: 1, duration: 0.03)
        let off = SCNAction.fadeOpacity(to: 0, duration: 0.12)
        bolt.runAction(.sequence([on, .wait(duration: 0.08), off, .wait(duration: 0.06), on, .wait(duration: 0.05), off]))
        let light = flashLight.light
        flashLight.runAction(.sequence([
            .customAction(duration: 0.02) { _, _ in light?.intensity = 2600 },
            .wait(duration: 0.1),
            .customAction(duration: 0.02) { _, _ in light?.intensity = 0 },
            .wait(duration: 0.06),
            .customAction(duration: 0.02) { _, _ in light?.intensity = 1800 },
            .wait(duration: 0.06),
            .customAction(duration: 0.02) { _, _ in light?.intensity = 0 },
        ]))
    }

    // MARK: Helpers

    private static func mix(_ a: NSColor, _ b: NSColor, _ t: Double) -> NSColor {
        let t = CGFloat(min(max(t, 0), 1))
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return a }
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t, alpha: 1)
    }

    /// Soft radial glow around the sun.
    private static let haloImage: NSImage = {
        let size = NSSize(width: 128, height: 128)
        return NSImage(size: size, flipped: false) { rect in
            let g = NSGradient(colors: [NSColor(white: 1, alpha: 0.75), NSColor(white: 1, alpha: 0.18), NSColor(white: 1, alpha: 0)],
                               atLocations: [0, 0.4, 1], colorSpace: .sRGB)
            g?.draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
            return true
        }
    }()

    /// A soft puff of steam.
    private static let puffImage: NSImage = {
        let size = NSSize(width: 64, height: 64)
        return NSImage(size: size, flipped: false) { rect in
            let g = NSGradient(colors: [NSColor(white: 1, alpha: 0.9), NSColor(white: 1, alpha: 0)])
            g?.draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
            return true
        }
    }()

    /// A raindrop: a white dot the particle system stretches along its fall.
    private static let dropImage: NSImage = {
        let size = NSSize(width: 16, height: 16)
        return NSImage(size: size, flipped: false) { rect in
            let g = NSGradient(colors: [.white, NSColor(white: 1, alpha: 0)])
            g?.draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
            return true
        }
    }()
}
