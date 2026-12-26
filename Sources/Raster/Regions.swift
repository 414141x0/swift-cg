// Raster/Regions.swift
// What two shapes have together: all of both, what is in both, or in one of them only.

/// How two shapes are put together.
public enum RegionOperation: UInt8, Sendable { case union, intersection, subtraction, difference }

/// A path whose numbers have twice the digits.
package struct Curves: Sendable {
    package var verbs: [Path.Verb] = [], points: [SIMD2<Double>] = []
    package init() {}
    package init(_ verbs: [Path.Verb], _ points: [SIMD2<Double>]) { self.verbs = verbs; self.points = points }
}

/// Finds out how shapes lie on each other.
///
/// Curves become lines, and lines go through the points of a fine grid. Everything after that is done with whole numbers, so nothing is ever nearly the case.
/// They are cut wherever they meet, and only those stay that have the inside on one side and the outside on the other. Each still knows which part of
/// which curve it was, so that the result is made of curves again.
package struct Regions {
    private typealias V = SIMD2<Double>
    private typealias Place = SIMD2<Int>

    /// A line or curve. A line has its ends in `p0` and `p3`.
    private struct Piece {
        var verb: Path.Verb, p0: V, p1: V, p2: V, p3: V
        func point(_ t: Double) -> V {
            let u = 1 - t
            return switch verb {
            case .quad: u * u * p0 + 2 * u * t * p1 + t * t * p3
            case .cubic: u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3
            default: u * p0 + t * p3
            }
        }
        func direction(_ t: Double) -> V {
            let u = 1 - t
            return switch verb {
            case .quad: 2 * u * (p1 - p0) + 2 * t * (p3 - p1)
            case .cubic: 3 * u * u * (p1 - p0) + 6 * u * t * (p2 - p1) + 3 * t * t * (p3 - p2)
            default: p3 - p0
            }
        }
        /// From `a` to `b`, which may be the other way around.
        func part(_ a: Double, _ b: Double) -> Piece {
            if a == 0, b == 1 { return self }
            let s = point(a), e = point(b), k = (b - a) / (verb == .quad ? 2 : 3)
            if verb == .quad { let c = s + direction(a) * k; return Piece(verb: verb, p0: s, p1: c, p2: c, p3: e) }
            return Piece(verb: verb, p0: s, p1: s + direction(a) * k, p2: e - direction(b) * k, p3: e)
        }
    }
    /// A short line between two places, and the part of a piece that it stands for.
    private struct Edge {
        var a: Place, b: Place, piece: Int, from: Double, to: Double, isSecond: Bool
        /// How often the shapes go along it, upwards or to the right, and how often they go around what is to the left and to the right of it.
        var turns = SIMD2<Int>.zero, left = SIMD2<Int>.zero, right = SIMD2<Int>.zero
        /// Upwards, or to the right if it is level.
        var isForward: Bool { a.y != b.y ? a.y < b.y : a.x < b.x }
        var reversed: Edge { var e = self; e.a = b; e.b = a; e.from = to; e.to = from; return e }
    }

    private var pieces: [Piece] = [], edges: [Edge] = [], firstOfSecond = 0
    /// The first and last pieces of lines that end where they began.
    private var rings: [(first: Int, last: Int)] = []
    private var origin = V.zero, unit = 1.0
    private let ruleA: FillRule, ruleB: FillRule
    /// With as many places in each direction, the products of two distances still fit.
    private static var places: Double { 67_108_864 }

    /// - Parameter isLine: Whether the second one is only lines, which have no inside. Where it is open, it isn't closed.
    package init(_ a: Curves, _ ruleA: FillRule, _ b: Curves = Curves(), _ ruleB: FillRule = .nonZero, isLine: Bool = false) {
        self.ruleA = ruleA; self.ruleB = ruleB
        var low = V(repeating: .infinity), high = V(repeating: -.infinity)
        for p in a.points + b.points where p.x.isFinite && p.y.isFinite { low = V(min(low.x, p.x), min(low.y, p.y)); high = V(max(high.x, p.x), max(high.y, p.y)) }
        let size = max(high.x - low.x, high.y - low.y)
        guard size > 0, size.isFinite else { return }
        origin = low; unit = size / Self.places
        add(a, closes: true)
        firstOfSecond = pieces.count
        add(b, closes: !isLine)
        flatten()
        cut()
    }

    // MARK: - From curves to short lines

    private mutating func add(_ c: Curves, closes: Bool) {
        var i = 0, first = V.zero, at = first, start = pieces.count
        func isRight(_ n: Int) -> Bool { c.points[i..<i &+ n].allSatisfy { $0.x.isFinite && $0.y.isFinite } }
        func line(_ s: V, _ e: V) -> Piece { Piece(verb: .line, p0: s, p1: s, p2: e, p3: e) }
        for v in c.verbs {
            let n = switch v { case .move, .line: 1; case .quad: 2; case .cubic: 3; case .close: 0 }
            if !isRight(n) { i &+= n; continue }
            switch v {
            case .move:
                if closes, at != first { pieces.append(line(at, first)) }
                first = c.points[i]; at = first; start = pieces.count
            case .line: pieces.append(line(at, c.points[i])); at = c.points[i]
            case .quad: pieces.append(Piece(verb: .quad, p0: at, p1: c.points[i], p2: c.points[i], p3: c.points[i &+ 1])); at = c.points[i &+ 1]
            case .cubic: pieces.append(Piece(verb: .cubic, p0: at, p1: c.points[i], p2: c.points[i &+ 1], p3: c.points[i &+ 2])); at = c.points[i &+ 2]
            case .close:
                if at != first { pieces.append(line(at, first)) }
                if pieces.count > start { rings.append((start, pieces.count &- 1)) }
                at = first; start = pieces.count
            }
            i &+= n
        }
        if closes, at != first { pieces.append(line(at, first)) }
    }
    private func place(_ p: V) -> Place { let v = ((p - origin) / unit).rounded(.toNearestOrAwayFromZero); return Place(Int(v.x), Int(v.y)) }
    private func point(_ p: Place) -> V { origin + V(Double(p.x), Double(p.y)) * unit }

    private mutating func flatten() {
        for (i, p) in pieces.enumerated() {
            var steps = 1
            if p.verb != .line {
                // Wang's formula, for lines that stay within a 20,000th of the whole.
                let a = p.p0 - 2 * p.p1 + (p.verb == .quad ? p.p3 : p.p2), b = p.p1 - 2 * p.p2 + p.p3, k = p.verb == .quad ? 0.25 : 0.75
                let most = max((a * a).sum(), p.verb == .quad ? 0 : (b * b).sum()).squareRoot()
                steps = min(max(Int((most * k * 20_000 / (unit * Self.places)).squareRoot().rounded(.up)), 2), 512)
            }
            var last = place(p.p0), from = 0.0
            for s in 1...steps {
                let t = Double(s) / Double(steps), next = place(s == steps ? p.p3 : p.point(t))
                if next == last { continue }
                edges.append(Edge(a: last, b: next, piece: i, from: from, to: t, isSecond: i >= firstOfSecond))
                last = next; from = t
            }
            // What was too short to be a line belongs to the one before.
            if from < 1, let e = edges.last, e.piece == i { edges[edges.count &- 1].to = 1 }
        }
    }

    // MARK: - Cutting

    private static func cross(_ a: Place, _ b: Place) -> Int { a.x &* b.y &- a.y &* b.x }
    /// Cuts lines where they meet, until they only do so at their ends. A place that is rounded can bring two lines together that weren't before.
    private mutating func cut() {
        for _ in 0..<16 {
            var cuts: [(edge: Int, at: Place)] = []
            func add(_ i: Int, _ p: Place) { if p != edges[i].a, p != edges[i].b { cuts.append((i, p)) } }
            func reaches(_ e: Edge, _ p: Place) -> Bool { p.x >= min(e.a.x, e.b.x) && p.x <= max(e.a.x, e.b.x) && p.y >= min(e.a.y, e.b.y) && p.y <= max(e.a.y, e.b.y) }
            let boxes = edges.map { (min($0.a.x, $0.b.x), max($0.a.x, $0.b.x), min($0.a.y, $0.b.y), max($0.a.y, $0.b.y)) }
            let order = edges.indices.sorted { boxes[$0].0 < boxes[$1].0 }
            var active: [Int] = []
            for i in order {
                let e = edges[i], box = boxes[i], d = e.b &- e.a
                var kept = 0
                for k in active.indices {
                    let j = active[k], o = boxes[j]
                    if o.1 < box.0 { continue }
                    active[kept] = j; kept &+= 1
                    if o.3 < box.2 || o.2 > box.3 { continue }
                    let f = edges[j], g = f.b &- f.a
                    let s = Self.cross(d, f.a &- e.a), t = Self.cross(d, f.b &- e.a), u = Self.cross(g, e.a &- f.a), v = Self.cross(g, e.b &- f.a)
                    if s == 0, reaches(e, f.a) { add(i, f.a) }
                    if t == 0, reaches(e, f.b) { add(i, f.b) }
                    if u == 0, reaches(f, e.a) { add(j, e.a) }
                    if v == 0, reaches(f, e.b) { add(j, e.b) }
                    if (s < 0) != (t < 0), (u < 0) != (v < 0), s != 0, t != 0, u != 0, v != 0 {
                        let k = Double(u) / Double(u &- v), p = (V(Double(d.x), Double(d.y)) * k).rounded(.toNearestOrAwayFromZero), at = e.a &+ Place(Int(p.x), Int(p.y))
                        add(i, at); add(j, at)
                    }
                }
                active.removeLast(active.count &- kept)
                active.append(i)
            }
            if cuts.isEmpty { return }
            var found = [[Place]](repeating: [], count: edges.count), new: [Edge] = []
            for c in cuts { found[c.edge].append(c.at) }
            for (i, e) in edges.enumerated() {
                if found[i].isEmpty { new.append(e); continue }
                func away(_ p: Place) -> Int { let v = p &- e.a; return v.x &* v.x &+ v.y &* v.y }
                let whole = Double(away(e.b)).squareRoot()
                var last = e
                for p in found[i].sorted(by: { away($0) < away($1) }) where p != last.a {
                    var part = last
                    part.b = p; part.to = e.from + (e.to - e.from) * min(Double(away(p)).squareRoot() / whole, 1)
                    new.append(part)
                    last.a = p; last.from = part.to
                }
                if last.a != last.b { new.append(last) }
            }
            edges = new
        }
    }

    // MARK: - Inside and outside

    /// Each line once, with how often the shapes go around both sides.
    private func classified() -> [Edge] {
        func isBefore(_ p: Edge, _ q: Edge) -> Bool { p.a.x != q.a.x ? p.a.x < q.a.x : p.a.y != q.a.y ? p.a.y < q.a.y : p.b.x != q.b.x ? p.b.x < q.b.x : p.b.y < q.b.y }
        var all: [Edge] = []
        for e in (edges.map { e in
            var f = e.isForward ? e : e.reversed
            f.turns[e.isSecond ? 1 : 0] = e.isForward ? 1 : -1
            return f
        }.sorted(by: isBefore)) {
            if let l = all.last, l.a == e.a, l.b == e.b {
                all[all.count &- 1].turns &+= e.turns
                // Straight lines are easier to go on with.
                if pieces[l.piece].verb != .line, pieces[e.piece].verb == .line { var f = e; f.turns = all[all.count &- 1].turns; all[all.count &- 1] = f }
            } else { all.append(e) }
        }
        all.removeAll { $0.turns == .zero && !$0.isSecond }
        Self.sweep(&all, isLevel: false); Self.sweep(&all, isLevel: true)
        return all
    }
    /// Goes from the middle of each line to the left, or downwards from those that are level, and counts what it meets. Everything is doubled, so that a middle is a whole number.
    private static func sweep(_ all: inout [Edge], isLevel: Bool) {
        // Along which axis lines are met, and which way they go there.
        let x = isLevel ? 1 : 0, y = isLevel ? 0 : 1
        let lines = all.indices.filter { all[$0].a[y] != all[$0].b[y] }.sorted { min(all[$0].a[y], all[$0].b[y]) < min(all[$1].a[y], all[$1].b[y]) }
        let asked = all.indices.filter { (all[$0].a.y == all[$0].b.y) == isLevel }.sorted { all[$0].a[y] &+ all[$0].b[y] < all[$1].a[y] &+ all[$1].b[y] }
        var next = 0, active: [Int] = []
        for i in asked {
            let e = all[i], middle = e.a &+ e.b
            while next < lines.count, 2 &* min(all[lines[next]].a[y], all[lines[next]].b[y]) <= middle[y] { active.append(lines[next]); next &+= 1 }
            active.removeAll { 2 &* max(all[$0].a[y], all[$0].b[y]) <= middle[y] }
            var turns = SIMD2<Int>.zero
            for j in active where j != i {
                let f = all[j], isUp = f.a[y] < f.b[y], a = isUp ? f.a : f.b, b = isUp ? f.b : f.a, d = b &- a, m = middle &- 2 &* a
                let side = d[x] &* m[y] &- d[y] &* m[x]
                // One that goes down to the left of here goes around us, as does one that goes right below.
                if side < 0 { turns = isUp == isLevel ? turns &+ f.turns : turns &- f.turns }
            }
            all[i].right = isLevel ? turns : turns &- e.turns
            all[i].left = isLevel ? turns &+ e.turns : turns
        }
    }
    private static func isIn(_ turns: Int, _ rule: FillRule) -> Bool { rule == .nonZero ? turns != 0 : turns & 1 != 0 }

    // MARK: - Results

    /// The outlines of what is left, each going counter-clockwise around what is inside where y points up.
    private func outlines(_ isIn: (SIMD2<Int>) -> Bool) -> [[Edge]] {
        var kept: [Edge] = []
        for e in classified() {
            let l = isIn(e.left), r = isIn(e.right)
            if l != r { kept.append(l ? e : e.reversed) }
        }
        func isBefore(_ p: Place, _ q: Place) -> Bool { p.x != q.x ? p.x < q.x : p.y < q.y }
        kept.sort { isBefore($0.a, $1.a) }
        /// The first line that starts at a place.
        func first(_ p: Place) -> Int {
            var low = 0, high = kept.count
            while low < high { let m = (low &+ high) / 2; if isBefore(kept[m].a, p) { low = m &+ 1 } else { high = m } }
            return low
        }
        var isUsed = [Bool](repeating: false, count: kept.count), all: [[Edge]] = []
        for start in kept.indices where !isUsed[start] {
            var outline: [Edge] = [], i = start
            while true {
                isUsed[i] = true; outline.append(kept[i])
                let e = kept[i], back = e.a &- e.b
                if e.b == kept[start].a { break }
                // Where several go on, the next one clockwise from where we came has the same inside.
                var best = -1, k = first(e.b)
                while k < kept.count, kept[k].a == e.b {
                    if !isUsed[k], best < 0 || Self.isSooner(kept[k].b &- e.b, kept[best].b &- e.b, clockwiseFrom: back) { best = k }
                    k &+= 1
                }
                if best < 0 { break }
                i = best
            }
            // What is thinner than the grid isn't there.
            var area = 0, length = 0
            for e in outline { area &+= Self.cross(e.a &- outline[0].a, e.b &- outline[0].a); let d = e.b &- e.a; length &+= Int(max(d.x.magnitude, d.y.magnitude)) }
            if area.magnitude > UInt(4 &* length) { all.append(outline) }
        }
        return all
    }
    private static func isSooner(_ p: Place, _ q: Place, clockwiseFrom o: Place) -> Bool {
        func half(_ v: Place) -> Int { let c = cross(o, v); return c < 0 ? 0 : c > 0 ? 2 : o.x &* v.x &+ o.y &* v.y > 0 ? 3 : 1 }
        let a = half(p), b = half(q)
        return a != b ? a < b : cross(p, q) < 0
    }

    /// Consecutive lines of the same piece.
    private struct Run { var piece: Int, from: Double, to: Double, a: Place, b: Place }
    private func runs(_ edges: [Edge], isClosed: Bool) -> [Run] {
        var all: [Run] = []
        func goesOn(_ r: Run, _ e: Run) -> Bool {
            if r.b != e.a { return false }
            if r.piece == e.piece, (r.to - e.from).magnitude < 1e-9, (r.to > r.from) == (e.to > e.from) { return true }
            guard pieces[r.piece].verb == .line, pieces[e.piece].verb == .line else { return false }
            // Straight on, for lines of different shapes. The grid bends those that were cut a little.
            let p = r.b &- r.a, q = e.b &- e.a, d = pieces[r.piece].p3 - pieces[r.piece].p0, f = pieces[e.piece].p3 - pieces[e.piece].p0
            return p.x &* q.x &+ p.y &* q.y > 0 && (d.x * f.y - d.y * f.x).magnitude <= 1e-9 * ((d * d).sum() * (f * f).sum()).squareRoot() && Self.cross(p, q).magnitude <= UInt(4 &* max(p.x.magnitude, p.y.magnitude, q.x.magnitude, q.y.magnitude))
        }
        func join(_ r: Run, _ e: Run) -> Run { Run(piece: r.piece, from: r.from, to: r.piece == e.piece ? e.to : .nan, a: r.a, b: e.b) }
        for e in edges {
            let r = Run(piece: e.piece, from: e.from, to: e.to, a: e.a, b: e.b)
            if let l = all.last, goesOn(l, r) { all[all.count &- 1] = join(l, r) } else { all.append(r) }
        }
        if isClosed, all.count > 1, let l = all.last, goesOn(l, all[0]) { all[0] = join(l, all[0]); all.removeLast() }
        return all
    }

    /// Where one run goes over into the next, better than the grid has it.
    private func corner(_ r: inout Run, _ e: inout Run) -> V {
        let p = pieces[r.piece], q = pieces[e.piece], near = point(r.b)
        func end(_ p: Piece, _ t: Double) -> V? { t == 0 ? p.p0 : t == 1 ? p.p3 : nil }
        if let v = end(p, r.to), place(v) == r.b { return v }
        if let v = end(q, e.from), place(v) == r.b { return v }
        // Newton's method, with both at once.
        func start(_ p: Piece, _ t: Double) -> Double {
            if !t.isNaN { return t }
            let d = p.p3 - p.p0
            return ((near - p.p0) * d).sum() / max((d * d).sum(), .leastNormalMagnitude)
        }
        var s = start(p, r.to), t = start(q, e.from)
        for _ in 0..<8 {
            let d = q.point(t) - p.point(s), a = p.direction(s), b = q.direction(t), k = a.x * b.y - a.y * b.x
            if k.magnitude < 1e-12 * ((a * a).sum() * (b * b).sum()).squareRoot() { return near }
            s += (d.x * b.y - d.y * b.x) / k; t += (d.x * a.y - d.y * a.x) / k
        }
        let v = p.point(s), away = v - near
        // The lines that stand for curves can be a little off, but not more.
        guard (away * away).sum().squareRoot() < unit * Self.places / 5_000, s > -1e-6, s < 1 + 1e-6, t > -1e-6, t < 1 + 1e-6 else { return near }
        r.to = min(max(s, 0), 1); e.from = min(max(t, 0), 1)
        return v
    }

    private func write(_ outline: [Edge], isClosed: Bool, into out: inout Curves) {
        var runs = runs(outline, isClosed: isClosed)
        if runs.isEmpty { return }
        let n = runs.count
        var corners = [V](repeating: .zero, count: n)
        for i in 0..<n {
            let next = (i &+ 1) % n
            if !isClosed, next == 0 { let r = runs[i], p = pieces[r.piece]; corners[i] = r.to.isNaN ? point(r.b) : p.point(r.to); continue }
            if n == 1 { let r = runs[0]; corners[0] = r.to.isNaN ? point(r.b) : pieces[r.piece].point(r.to); continue }
            var a = runs[i], b = runs[next]
            corners[i] = corner(&a, &b)
            runs[i] = a; runs[next] = b
        }
        var at = isClosed ? corners[n &- 1] : pieces[runs[0].piece].point(runs[0].from)
        out.verbs.append(.move); out.points.append(at)
        for (i, r) in runs.enumerated() {
            let p = pieces[r.piece], end = corners[i]
            if p.verb == .line || r.to.isNaN {
                // The last line of an outline is there without being said.
                if !(isClosed && i == n &- 1) { out.verbs.append(.line); out.points.append(end) }
            } else {
                let c = p.part(r.from, r.to), a = c.p1 + (at - c.p0), b = c.p2 + (end - c.p3)
                out.verbs.append(p.verb)
                if p.verb == .quad { out.points.append((a + b) / 2) } else { out.points.append(a); out.points.append(b) }
                out.points.append(end)
            }
            at = end
        }
        if isClosed { out.verbs.append(.close) }
    }

    private func combined(_ op: RegionOperation) -> [[Edge]] {
        let ruleA = ruleA, ruleB = ruleB
        return outlines { t in
            let a = Self.isIn(t.x, ruleA), b = Self.isIn(t.y, ruleB)
            return switch op { case .union: a || b; case .intersection: a && b; case .subtraction: a && !b; case .difference: a != b }
        }
    }
    /// A shape whose outlines don't cross, to be filled with either rule.
    package func shape(_ op: RegionOperation) -> Curves {
        var out = Curves()
        for o in combined(op) { write(o, isClosed: true, into: &out) }
        return out
    }
    package func isEmpty(_ op: RegionOperation) -> Bool { combined(op).isEmpty }

    /// Each connected part of the first shape with its holes.
    package func parts() -> [Curves] {
        let all = combined(.union), areas = all.map { o in o.reduce(0) { $0 &+ Self.cross($1.a &- o[0].a, $1.b &- o[0].a) } }
        var found = all.indices.filter { areas[$0] > 0 }.map { (outline: $0, holes: [Int]()) }
        for h in all.indices where areas[h] < 0 {
            // The smallest that is around it.
            let e = all[h][0], middle = e.a &+ e.b
            var best = -1
            for k in found.indices where areas[found[k].outline] > -areas[h] && (best < 0 || areas[found[k].outline] < areas[found[best].outline]) {
                var turns = 0
                for f in all[found[k].outline] {
                    let isUp = f.a.y < f.b.y, a = isUp ? f.a : f.b, b = isUp ? f.b : f.a, d = b &- a, m = middle &- 2 &* a
                    if 2 &* a.y <= middle.y, 2 &* b.y > middle.y, d.x &* m.y &- d.y &* m.x < 0 { turns &+= isUp ? -1 : 1 }
                }
                if turns != 0 { best = k }
            }
            if best >= 0 { found[best].holes.append(h) }
        }
        return found.map { f in
            var out = Curves()
            for i in [f.outline] + f.holes { write(all[i], isClosed: true, into: &out) }
            return out
        }
    }

    /// The parts of the second path, which is only lines, that are inside or outside of the first shape.
    package func lines(isInside: Bool) -> Curves {
        let known = classified(), ruleA = ruleA
        func isBefore(_ p: Edge, _ q: Edge) -> Bool { p.a.x != q.a.x ? p.a.x < q.a.x : p.a.y != q.a.y ? p.a.y < q.a.y : p.b.x != q.b.x ? p.b.x < q.b.x : p.b.y < q.b.y }
        var chains: [[Edge]] = []
        for e in edges where e.isSecond {
            let f = e.isForward ? e : e.reversed
            var low = 0, high = known.count
            while low < high { let m = (low &+ high) / 2; if isBefore(known[m], f) { low = m &+ 1 } else { high = m } }
            let goesOn = chains.last?.last.map { $0.b == e.a && ($0.piece == e.piece ? $0.to == e.from : $0.piece &+ 1 == e.piece && $0.to == 1 && e.from == 0) } ?? false
            // On the edge doesn't count as inside. What is as short as the grid is fine goes with what is before it: it only touches a corner.
            let d = e.b &- e.a, isTiny = max(d.x.magnitude, d.y.magnitude) <= 2
            let isIn = low < known.count && Self.isIn(known[low].left.x, ruleA) && Self.isIn(known[low].right.x, ruleA)
            if isTiny ? goesOn : isIn == isInside { if goesOn { chains[chains.count &- 1].append(e) } else { chains.append([e]) } }
        }
        var out = Curves()
        for r in rings.reversed() {
            guard let a = chains.lastIndex(where: { $0[0].piece == r.first && $0[0].from == 0 }), let z = chains.lastIndex(where: { $0[$0.count &- 1].piece == r.last && $0[$0.count &- 1].to == 1 }) else { continue }
            if a == z { write(chains[a], isClosed: true, into: &out) } else { chains[z] += chains[a] }
            chains.remove(at: a)
        }
        for c in chains { write(c, isClosed: false, into: &out) }
        return out
    }
}

extension Path {
    package var curves: Curves { Curves(verbs, points.map { SIMD2(Double($0.x), Double($0.y)) }) }
    package init(_ c: Curves) { self.init(); verbs = c.verbs; points = c.points.map { Point2D(x: Float($0.x), y: Float($0.y)) } }

    /// This shape together with another one. Curves stay curves, and no two outlines of the result cross.
    public func combined(_ op: RegionOperation, with other: Path, _ rule: FillRule = .nonZero, _ otherRule: FillRule = .nonZero) -> Path {
        Path(Regions(curves, rule, other.curves, otherRule).shape(op))
    }
    /// The same shape without outlines that cross.
    public func simplified(_ rule: FillRule = .nonZero) -> Path { Path(Regions(curves, rule).shape(.union)) }
}
