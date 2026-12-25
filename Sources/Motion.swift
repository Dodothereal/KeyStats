// Match the template's normalized camera curve. Starts at rest and
// reaches the destination with zero velocity and acceleration.
func unit(_ x: Double) -> Double { max(0, min(1, x)) }
func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func settle(_ input: Double) -> Double {
    let t = unit(input)
    return t * t * (6 + t * (3 * t - 8))
}
