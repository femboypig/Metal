#if os(iOS)
import Audio
import Design
import Match
import Foundation

struct PulseMotion {
    var playing = false
    var mode = Mode.forYou
    var palette = PulsePalette.neutral
    var presentation = SIMD4<Float>(0, 0.43, 0, 0.35)
    private var frame = PulseAudioFrame()
    private var age: Float = 0
    private var inner: Float = 0
    private var outer: Float = 0
    private var remix: Float = 0
    private var tempo: Float = 100
    private var dynamics = Mode.forYou.dynamics
    private var colors = PulsePalette.neutral
    private var tint = Mode.forYou.tint
    private var uniforms = PulseUniforms()

    mutating func receive(_ frame: PulseAudioFrame, delay: Float) {
        self.frame = frame
        age = delay
    }

    mutating func shake() { remix = 1 }

    mutating func step(_ dt: Float, size: SIMD2<Float>, dark: Bool, reduced: Bool, detail: Float) -> PulseUniforms {
        age += dt
        let audio = playing && age < 0.32 ? frame : PulseAudioFrame()
        func envelope(_ value: Float, _ target: Float, _ attack: Float, _ release: Float) -> Float {
            value + (target - value) * (1 - exp(-dt * (target > value ? attack : release)))
        }
        let shape: Float = reduced ? 0.16 : 1
        let transient: Float = reduced ? 0 : 1
        let phase = audio.beatPhase + age * audio.bpm / 60
        let cycle = phase - floor(phase)
        let beat = exp(-cycle * 7) * audio.beatConfidence
        uniforms.bands.x = envelope(uniforms.bands.x, audio.subBass * shape, 13, 3.2)
        uniforms.bands.y = envelope(uniforms.bands.y, audio.bass * shape, 20, 7)
        uniforms.bands.z = envelope(uniforms.bands.z, audio.midrange * shape, 7, 3.5)
        uniforms.bands.w = envelope(uniforms.bands.w, audio.treble * shape, 16, 5)
        uniforms.impact.x = envelope(uniforms.impact.x, audio.onset * transient, 40, 13)
        uniforms.impact.y = envelope(uniforms.impact.y, audio.flux * transient, 19, 6)
        uniforms.impact.z = envelope(uniforms.impact.z, beat * transient, 24, 11)
        uniforms.impact.w = envelope(uniforms.impact.w, audio.loudness, 9, 3)
        uniforms.texture.x = envelope(uniforms.texture.x, audio.centroid, 2.8, 2)
        uniforms.texture.y = envelope(uniforms.texture.y, audio.flatness * shape, 5, 2)
        uniforms.texture.z = envelope(uniforms.texture.z, audio.stereoWidth * shape, 3, 2)
        uniforms.texture.w = envelope(uniforms.texture.w, audio.stereoPan * shape, 4, 3)
        uniforms.character.x = envelope(uniforms.character.x, audio.dynamics * shape, 1.1, 0.45)
        uniforms.character.y = envelope(uniforms.character.y, audio.vocal * shape, 4, 2)
        let texture = 0.24 * audio.midrange + 0.23 * audio.loudness + 0.22 * audio.dynamics
        uniforms.character.z = envelope(uniforms.character.z, max(audio.structure, texture), 0.65, 0.40)
        remix = reduced ? 0 : remix * exp(-dt * 4.5)
        uniforms.character.w = remix
        let slow = 1 - exp(-dt * 2.6)
        let color = 1 - exp(-dt * 3.0)
        dynamics += (mode.dynamics - dynamics) * slow
        tint += (mode.tint - tint) * color
        colors = colors.mix(with: palette, fraction: color)

        let hinted = audio.bpm > 0 ? audio.bpm : 98
        let strength = max(0.25, audio.beatConfidence)
        tempo = envelope(tempo, 98 + (hinted - 98) * strength, 1.6, 1.6)
        let speed = tempo / 110 * dynamics.x
        let innerEnergy = 0.16 + 0.29 * uniforms.bands.z + 0.16 * uniforms.character.z
        let outerEnergy = 0.08 + 0.16 * uniforms.bands.x + 0.23 * uniforms.impact.y
        if !reduced {
            inner += dt * speed * innerEnergy
            outer += dt * (0.65 + speed * 0.45) * outerEnergy
        }
        uniforms.viewport = SIMD4(size.x, size.y, inner, dark ? 1 : 0)
        uniforms.presentation = presentation
        uniforms.presentation.z = reduced ? 1 : 0
        uniforms.flow = SIMD4(outer, dynamics.y, detail * dynamics.z, dynamics.w)
        uniforms.primary = SIMD4(colors.primary, 0)
        uniforms.secondary = SIMD4(colors.secondary, 0)
        uniforms.accent = SIMD4(colors.accent, 0)
        uniforms.tint = SIMD4(tint, 0)
        return uniforms
    }
}
#endif
