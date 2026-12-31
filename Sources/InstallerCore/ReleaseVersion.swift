import Foundation

public enum ReleaseVersion {
    /// "1.2.10" > "1.2.9"; missing parts count as zero.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(whereSeparator: { $0 == "." || $0 == "-" }).map { Int($0) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Tag from a github.com/<repo>/releases/latest redirect target.
    public static func tag(fromReleaseURL url: String) -> String? {
        guard let r = url.range(of: "/releases/tag/") else { return nil }
        let tag = String(url[r.upperBound...])
        return tag.isEmpty ? nil : tag
    }
}
