import Foundation

public struct ExGaussianParameters: Codable, Sendable {
    public let mu: Double
    public let sigma: Double
    public let tau: Double
}

/// Fits a Gaussian convolved with an exponential using a three-dimensional Nelder–Mead simplex.
/// Time units follow the input. Positive scale parameters are optimized in log space.
public enum ExGaussianMLE {
    public static func fit(_ values: [Double]) -> ExGaussianParameters? {
        guard values.count >= 8, let mean = AnalyticsEngine.mean(values),
              let sd = AnalyticsEngine.standardDeviation(values), sd > 0 else { return nil }
        // Standardizing makes the objective numerically comparable for seconds and milliseconds.
        let samples = values.map { ($0 - mean) / sd }
        let skewness = samples.reduce(0) { $0 + pow($1, 3) } / Double(samples.count)
        let tau = min(0.95, max(0.1, cbrt(max(0, skewness) / 2)))
        let sigma = sqrt(max(0.05, 1 - tau * tau))
        let initial = [-tau, log(sigma), log(tau)]

        func objective(_ p: [Double]) -> Double {
            guard p.allSatisfy(\.isFinite), abs(p[0]) < 100,
                  (-12...5).contains(p[1]), (-12...5).contains(p[2]) else { return .infinity }
            let s = exp(p[1])
            let t = exp(p[2])
            return samples.reduce(0.0) { loss, x in
                let a = (p[0] + s * s / t - x) / (sqrt(2) * s)
                let logDensity = -log(2 * t) + (p[0] - x) / t + s * s / (2 * t * t) + logErfc(a)
                return loss - logDensity
            }
        }

        var simplex = [initial]
        for i in 0..<3 {
            var vertex = initial
            vertex[i] += 0.20
            simplex.append(vertex)
        }
        for _ in 0..<700 {
            simplex.sort { objective($0) < objective($1) }
            let best = simplex[0]
            let worst = simplex[3]
            if abs(objective(worst) - objective(best)) < 1e-8,
               zip(best, worst).allSatisfy({ abs($0 - $1) < 1e-5 }) { break }
            let centroid = (0..<3).map { i in (simplex[0][i] + simplex[1][i] + simplex[2][i]) / 3 }
            func point(_ scale: Double) -> [Double] {
                zip(centroid, worst).map { $0 + scale * ($0 - $1) }
            }
            let reflected = point(1)
            let reflectedValue = objective(reflected)
            if reflectedValue < objective(best) {
                let expanded = point(2)
                simplex[3] = objective(expanded) < reflectedValue ? expanded : reflected
            } else if reflectedValue < objective(simplex[2]) {
                simplex[3] = reflected
            } else {
                let contracted = point(reflectedValue < objective(worst) ? 0.5 : -0.5)
                if objective(contracted) < min(reflectedValue, objective(worst)) {
                    simplex[3] = contracted
                } else {
                    for i in 1..<4 {
                        simplex[i] = zip(best, simplex[i]).map { ($0 + $1) / 2 }
                    }
                }
            }
        }
        guard let best = simplex.min(by: { objective($0) < objective($1) }), objective(best).isFinite else { return nil }
        return ExGaussianParameters(mu: mean + best[0] * sd, sigma: exp(best[1]) * sd, tau: exp(best[2]) * sd)
    }

    private static func logErfc(_ x: Double) -> Double {
        if x < 8 { return log(erfc(x)) }
        // Asymptotic expansion avoids erfc underflow in the positive tail.
        let inverse = 1 / (2 * x * x)
        let correction = 1 - inverse + 3 * inverse * inverse - 15 * pow(inverse, 3)
        return -x * x - log(x) - 0.5 * log(Double.pi) + log(correction)
    }
}
