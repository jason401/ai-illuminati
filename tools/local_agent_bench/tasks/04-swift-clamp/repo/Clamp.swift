// Keeps a value inside a range; used for slider positions.
func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
    if value < low { return high }
    if value > high { return low }
    return value
}
