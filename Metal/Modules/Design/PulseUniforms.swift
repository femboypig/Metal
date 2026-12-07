package struct PulseUniforms {
    package init() {}

    package var viewport: SIMD4<Float> = .zero // pixels, inner time, dark
    package var presentation: SIMD4<Float> = .zero // expansion, center, reduced motion, compact height
    package var bands: SIMD4<Float> = .zero // sub, bass, mid, treble
    package var impact: SIMD4<Float> = .zero // onset, flux, beat, loudness
    package var texture: SIMD4<Float> = .zero // centroid, flatness, width, pan
    package var character: SIMD4<Float> = .zero // dynamics, vocal, structure, remix
    package var flow: SIMD4<Float> = .zero // outer time, deformation, detail, glow
    package var primary: SIMD4<Float> = .zero
    package var secondary: SIMD4<Float> = .zero
    package var accent: SIMD4<Float> = .zero
    package var tint: SIMD4<Float> = .zero
    package var touchA: SIMD4<Float> = .zero // viewport x/y, age, strength
    package var touchB: SIMD4<Float> = .zero
    package var touchC: SIMD4<Float> = .zero
    package var burst: SIMD4<Float> = .zero // travel time, strength, launch angle seed, direction
}
