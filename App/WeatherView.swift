import SceneKit
import SwiftUI

/// Popover of the Digital Weather status item: an abstract nebula of particles that follows the load,
/// the current weather and what it is made of.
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
            SectionHeader("Z čeho se mlhovina skládá")
            ingredient("Žár · procesor", symbol: "flame.fill", color: .orange, value: r.heat,
                       text: Fmt.percent(r.cpu) + (r.cpuTemp.map { " · " + Fmt.temp($0) } ?? ""))
            ingredient("Hustota · paměť", symbol: "aqi.medium", color: .purple, value: r.clouds,
                       text: Fmt.percent(r.memTotal > 0 ? Double(r.memUsed) / Double(r.memTotal) : 0) + " · " + Fmt.gb(r.memUsed))
            ingredient("Jiskry · disk", symbol: "sparkles", color: .blue, value: r.rain, text: Fmt.rate(r.diskRate))
            ingredient("Vlnění · síť", symbol: "water.waves", color: .teal, value: r.wind, text: Fmt.rate(r.netRate))
            Text("Průměr za posledních \(Int(WeatherReading.window)) s. Mlhovinou otočíš tažením myši.")
                .font(.caption).foregroundStyle(.secondary)
            Divider().padding(.top, 2)
            PopoverFooter()
        }
        .padding(12)
        .frame(width: 340)
    }

    private func header(_ r: WeatherReading) -> some View {
        HStack(spacing: 10) {
            Image(systemName: r.condition.nebulaSymbol)
                .foregroundStyle(r.condition.nebulaColor.gradient)
                .font(.system(size: 28))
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

// MARK: - Nebula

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
        view.antialiasingMode = .multisampling2X
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.backgroundColor = .black
        context.coordinator.apply(reading, animated: false)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.apply(reading, animated: true)
    }
}

/// An abstract picture of the load: a glowing core inside a nebula of particles.
///
/// - CPU (heat): how fast the nebula swirls, its colour from cold blue through violet to glowing orange,
///   and how fast the core beats.
/// - Memory (clouds): how dense the nebula is and how big its particles are.
/// - Disk (rain): sparks shooting out of the core.
/// - Network (wind): turbulence rippling the nebula.
/// - Storm: the core flares now and then.
final class WeatherScene: NSObject, SCNSceneRendererDelegate {
    let scene = SCNScene()
    let camera = SCNNode()

    private let pivot = SCNNode()
    private let core = SCNNode()
    private let coreHalo = SCNNode()
    private let coreLight = SCNNode()
    private let nebula = SCNParticleSystem()
    private let dust = SCNParticleSystem()
    private let sparks = SCNParticleSystem()
    /// Layers that carry the particles round: the inner one turns faster, like a small galaxy.
    private let nebulaLayer = SCNNode()
    private let dustLayer = SCNNode()
    private let turbulence = SCNPhysicsField.noiseField(smoothness: 0.7, animationSpeed: 0.8)

    /// What the render thread eases the scene toward. Written on the main thread, read every frame.
    private struct Targets {
        var heat = 0.0, clouds = 0.0, rain = 0.0, wind = 0.0
        var storm = false
    }
    private let lock = NSLock()
    private var targets = Targets()

    // Render thread only: the eased values.
    private var eased = Targets()
    private var lastTime: TimeInterval?
    private var hasRendered = false
    private var beat = 0.0
    private var spin = 0.0
    private var nextFlare: TimeInterval = 0
    private var flareUntil: TimeInterval = 0
    private var current: WeatherReading?

    override init() {
        super.init()
        build()
    }

    // MARK: Building

    private func build() {
        scene.background.contents = NSColor.black

        let cam = SCNCamera()
        cam.fieldOfView = 42
        cam.wantsHDR = true
        cam.bloomIntensity = 0.7
        cam.bloomThreshold = 0.75
        cam.bloomBlurRadius = 8
        camera.camera = cam
        camera.position = SCNVector3(0, 0.9, 6.6)
        camera.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(camera)

        // Everything turns slowly, so even an idle Mac shows a living picture.
        pivot.eulerAngles = SCNVector3(0.35, 0, 0.12)
        pivot.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 70)))
        scene.rootNode.addChildNode(pivot)

        buildCore()
        buildNebula()
        buildSparks()
        buildFields()
    }

    private func buildCore() {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor.white
        m.emission.contents = NSColor.white
        let sphere = SCNSphere(radius: 0.16)
        sphere.segmentCount = 32
        sphere.materials = [m]
        core.geometry = sphere
        pivot.addChildNode(core)

        let plane = SCNPlane(width: 1.6, height: 1.6)
        let hm = SCNMaterial()
        hm.lightingModel = .constant
        hm.diffuse.contents = Self.glowImage
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        plane.materials = [hm]
        coreHalo.geometry = plane
        coreHalo.constraints = [SCNBillboardConstraint()]
        core.addChildNode(coreHalo)

        let light = SCNLight()
        light.type = .omni
        light.intensity = 0
        coreLight.light = light
        core.addChildNode(coreLight)
    }

    private func buildNebula() {
        // The nebula itself: big soft puffs, added together so dense parts glow.
        nebula.particleImage = Self.glowImage
        // A flattened disc, so the swirl reads like a small galaxy.
        nebula.emitterShape = SCNCylinder(radius: 1.7, height: 0.6)
        nebula.birthLocation = .volume
        nebula.birthRate = 120
        nebula.particleLifeSpan = 5
        nebula.particleLifeSpanVariation = 2
        nebula.particleVelocity = 0.05
        nebula.particleVelocityVariation = 0.05
        nebula.particleSize = 0.3
        nebula.particleSizeVariation = 0.15
        // Damping caps the speed the fields give the particles, so they swirl instead of flying off.
        nebula.dampingFactor = 2
        nebula.blendMode = .additive
        nebula.isAffectedByPhysicsFields = true
        nebula.isLightingEnabled = false
        nebula.particleColorVariation = SCNVector4(0.08, 0.1, 0.2, 0)
        nebula.propertyControllers = [.opacity: Self.fadeInOut(peak: 0.25)]
        // Local: the particles ride on their layer, so turning the layer swirls the nebula
        // and nothing drifts away from the core.
        nebula.isLocal = true
        pivot.addChildNode(nebulaLayer)
        nebulaLayer.addParticleSystem(nebula)

        // Fine dust in the same colours, so the shape reads even when the nebula is thin.
        dust.particleImage = Self.glowImage
        dust.emitterShape = SCNCylinder(radius: 2.2, height: 1.0)
        dust.birthLocation = .volume
        dust.birthRate = 160
        dust.particleLifeSpan = 6
        dust.particleLifeSpanVariation = 2
        dust.particleVelocity = 0.02
        dust.particleSize = 0.03
        dust.particleSizeVariation = 0.02
        dust.dampingFactor = 1.2
        dust.blendMode = .additive
        dust.isAffectedByPhysicsFields = true
        dust.isLightingEnabled = false
        dust.particleColorVariation = SCNVector4(0.1, 0.2, 0.3, 0)
        dust.propertyControllers = [.opacity: Self.fadeInOut(peak: 0.15)]
        dust.isLocal = true
        pivot.addChildNode(dustLayer)
        dustLayer.addParticleSystem(dust)
    }

    private func buildSparks() {
        sparks.particleImage = Self.glowImage
        sparks.emitterShape = SCNSphere(radius: 0.12)
        sparks.birthLocation = .surface
        sparks.emittingDirection = SCNVector3(0, 1, 0)
        sparks.spreadingAngle = 180
        sparks.birthRate = 0
        sparks.particleLifeSpan = 1.1
        sparks.particleLifeSpanVariation = 0.4
        sparks.particleVelocity = 2.2
        sparks.particleVelocityVariation = 0.8
        sparks.particleSize = 0.035
        sparks.stretchFactor = 0.06
        sparks.particleColor = NSColor(srgbRed: 0.75, green: 0.9, blue: 1, alpha: 1)
        sparks.blendMode = .additive
        sparks.isLightingEnabled = false
        sparks.dampingFactor = 1.2
        sparks.propertyControllers = [.opacity: Self.fadeInOut(peak: 0.05)]
        core.addParticleSystem(sparks)
    }

    private func buildFields() {
        // Network traffic ripples the nebula.
        turbulence.strength = 0
        let t = SCNNode()
        t.physicsField = turbulence
        pivot.addChildNode(t)
    }

    // MARK: Load

    func apply(_ r: WeatherReading, animated: Bool) {
        guard r != current else { return }
        current = r
        lock.lock()
        targets = Targets(heat: r.heat, clouds: r.clouds, rain: r.rain, wind: r.wind, storm: r.condition == .storm)
        lock.unlock()
    }

    /// Cold blue when idle, violet, then glowing orange and red under full load.
    private static func temperature(_ heat: Double) -> SIMD3<Double> {
        let stops: [SIMD3<Double>] = [SIMD3(0.25, 0.55, 1.0), SIMD3(0.55, 0.35, 1.0), SIMD3(0.95, 0.35, 0.75),
                                      SIMD3(1.0, 0.55, 0.2), SIMD3(1.0, 0.25, 0.1)]
        let x = min(max(heat, 0), 1) * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        let t = x - Double(i)
        return stops[i] + (stops[i + 1] - stops[i]) * t
    }

    private static func color(_ c: SIMD3<Double>, alpha: Double = 1) -> NSColor {
        NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: alpha)
    }

    // MARK: Per frame (render thread)

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        lock.lock()
        let t = targets
        lock.unlock()
        let dt = min(time - (lastTime ?? time), 0.1)
        lastTime = time
        // The first frame jumps straight to the load; after that everything eases (time constant ~0.7 s).
        let k = hasRendered ? 1 - exp(-dt * 1.4) : 1
        hasRendered = true
        eased.heat += (t.heat - eased.heat) * k
        eased.clouds += (t.clouds - eased.clouds) * k
        eased.rain += (t.rain - eased.rain) * k
        eased.wind += (t.wind - eased.wind) * k
        let e = eased

        // Colour of the whole nebula; the dust runs a little cooler, the sparks a little whiter.
        let hot = Self.temperature(e.heat)
        // Added together, so keep each puff faint: dense regions glow on their own.
        nebula.particleColor = Self.color(hot, alpha: 0.3)
        dust.particleColor = Self.color(Self.temperature(max(0, e.heat - 0.2)), alpha: 0.9)
        sparks.particleColor = Self.color(hot * 0.4 + SIMD3(0.6, 0.6, 0.6))

        // CPU swirls it, memory makes it dense, the network ripples it, the disk throws sparks.
        spin += dt * (0.12 + e.heat * 1.4)
        nebulaLayer.eulerAngles = SCNVector3(0, CGFloat(spin), 0)
        dustLayer.eulerAngles = SCNVector3(0, CGFloat(spin * 0.55), 0)
        nebula.birthRate = CGFloat(70 + e.clouds * 260)
        nebula.particleSize = CGFloat(0.26 + e.clouds * 0.22)
        dust.birthRate = CGFloat(120 + e.heat * 260)
        turbulence.strength = CGFloat(e.wind * 1.2)
        sparks.birthRate = CGFloat(e.rain * e.rain) * 300
        sparks.particleVelocity = CGFloat(1.6 + e.rain * 2)

        // The core beats: slowly and softly when idle, fast and bright under load.
        beat += dt * (0.8 + e.heat * 3.5) * 2 * .pi
        var glow = 0.75 + 0.25 * e.heat + 0.18 * (0.4 + e.heat) * sin(beat)

        // In a storm the core flares every few seconds.
        if t.storm {
            if nextFlare == 0 { nextFlare = time + 0.8 }
            if time >= nextFlare {
                nextFlare = time + Double.random(in: 1.4...4)
                flareUntil = time + 0.18
            }
        } else {
            nextFlare = 0
        }
        if time < flareUntil { glow += 1.6 }

        let s = CGFloat(0.85 + 0.25 * glow)
        core.scale = SCNVector3(s, s, s)
        core.geometry?.firstMaterial?.emission.contents = Self.color(SIMD3(1, 1, 1) * 0.6 + hot * 0.4)
        coreHalo.geometry?.firstMaterial?.multiply.contents = Self.color(hot * min(glow, 1.6) / 1.6)
        coreHalo.scale = SCNVector3(s * 1.2, s * 1.2, 1)
        coreLight.light?.color = Self.color(hot)
        coreLight.light?.intensity = CGFloat(300 * glow)
    }

    // MARK: Helpers

    /// Particles fade in, glow, and fade out; `peak` is where they are fully visible (0...1 of their life).
    private static func fadeInOut(peak: Double) -> SCNParticlePropertyController {
        let a = CAKeyframeAnimation()
        a.values = [0, 1, 0]
        a.keyTimes = [0, NSNumber(value: max(peak, 0.01)), 1]
        return SCNParticlePropertyController(animation: a)
    }

    /// A soft round glow, used for the core's halo and every particle: a Gaussian falloff drawn per pixel,
    /// so overlapping puffs blend into a cloud without visible edges.
    private static let glowImage: NSImage = {
        let n = 64
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = (Double(x) + 0.5) / Double(n) * 2 - 1, dy = (Double(y) + 0.5) / Double(n) * 2 - 1
                let a = UInt8(max(0, exp(-(dx * dx + dy * dy) * 4.5) - 0.011) * 255)
                let i = (y * n + x) * 4
                pixels[i] = a; pixels[i + 1] = a; pixels[i + 2] = a; pixels[i + 3] = a // premultiplied white
            }
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32)!
        pixels.withUnsafeBytes { src in rep.bitmapData!.update(from: src.bindMemory(to: UInt8.self).baseAddress!, count: n * n * 4) }
        let image = NSImage(size: NSSize(width: n, height: n))
        image.addRepresentation(rep)
        return image
    }()
}
