//! How far a loop turns about a point of its face's UV: the angle each coedge's image there (its
//! pcurve, or on a plane its curve projected; a coedge on a curved face without one, its curve
//! projected onto the surface) sweeps about the point, summed piece by piece, a piece halved until
//! its angle is certified, so no polyline of the boundary is ever taken for it. The one measure of
//! which side of a curved loop a point is on: the queries' (`query/in_face.zig`, over all of a
//! face's loops) and the checker's rule that a hole lies in its outer loop (`check.zig`). Loops of
//! lines and circles on a plane are counted by crossings instead, exactly (`math/ray_crossing.zig`).

const std = @import("std");
const vec = @import("../math/vec.zig");
const predicates = @import("../math/predicates.zig");
const trig = @import("../math/trig.zig");
const geometry = @import("../geometry/types.zig");
const surfaces = @import("../geometry/surfaces.zig");
const types = @import("types.zig");
const body_mod = @import("body.zig");
const traverse = @import("traverse.zig");
const Vec2 = vec.Vec2;
const Body = body_mod.Body;

/// How many times a coedge's piece may be halved while its swept angle is measured.
const MAX_DEPTH: u8 = 40;
/// The longest piece of a conic's image (a circle's or an ellipse's, in its parameter)
/// whose hull `sweptAngle` takes as the triangle of its ends and its end tangents'
/// meeting point: a quarter turn, the meeting point within √2 of the conic's size.
const CONIC_PIECE: f64 = std.math.pi / 2.0;
/// A free-form image's piece's swept angle is taken from its chord when it and both its
/// halves subtend below this (radians) and the halves' angles sum to the chord's within
/// `AGREE` (`sweptAngle`): sampled, not certified (M5).
const PIECE_ANGLE: f64 = 0.25;
/// How near, in radians, a free-form piece's halves' swept angles must sum to its chord's
/// for the chord's to stand (`PIECE_ANGLE`, `sweptAngle`): an angle's rounding.
const AGREE: f64 = 1e-9;
/// The Newton bound of the free-form kinds' projections.
pub const NEWTON_STEPS: u32 = geometry.PROJECT_STEPS;

/// The angle loop `l` sweeps about `uv` in its face's UV: a whole number of turns, to rounding,
/// counter-clockwise positive. Null when `uv` is on an edge's image to rounding (`sweptAngle`).
pub fn about(body: *const Body, l: types.LoopIndex, uv: Vec2) !?f64 {
    const face = body.face(body.loop(l).face);
    const surface = body.geometry.surface(face.surface);
    var total: f64 = 0;
    var first: ?Vec2 = null;
    var last: ?Vec2 = null;
    var it = traverse.Coedges.init(body, l);
    while (try it.next()) |c| {
        const coedge = body.coedge(c);
        const edge = body.edge(coedge.edge);
        const image: Image = .{ .body = body, .surface = surface, .box = face.uv_box, .edge = edge, .pcurve = coedge.pcurve, .p = uv };
        const from = if (coedge.same_sense) edge.t0 else edge.t1;
        const to = if (coedge.same_sense) edge.t1 else edge.t0;
        const a = image.at(from);
        const b = image.at(to);
        // The step across the joint from the coedge before (pcurves join within the
        // tolerance, not to the bit)
        if (last) |prev| total += angleBetween(prev, a);
        if (first == null) first = a;
        total += sweptAngle(image, image.shape(), from, to, a, b, 0) orelse return null;
        last = b;
    }
    if (first) |a| if (last) |b| {
        total += angleBetween(b, a);
    };
    return total;
}

/// Where coedge `c` starts in its face's UV, the image `about` turns by.
pub fn startOf(body: *const Body, c: types.CoedgeIndex) Vec2 {
    const coedge = body.coedge(c);
    const edge = body.edge(coedge.edge);
    const face = body.face(body.loop(coedge.loop).face);
    const image: Image = .{ .body = body, .surface = body.geometry.surface(face.surface), .box = face.uv_box, .edge = edge, .pcurve = coedge.pcurve, .p = .{ 0, 0 } };
    return image.at(if (coedge.same_sense) edge.t0 else edge.t1);
}

/// `uv` with each periodic direction's value moved by whole periods to the representative
/// nearest `box` (inside it when one is).
pub fn unwrap(surface: surfaces.Surface, box: geometry.Box2, uv: Vec2) Vec2 {
    if (box.isEmpty()) return uv;
    var out = uv;
    const domains = [2]geometry.Domain{ surface.domainU(), surface.domainV() };
    for (domains, 0..) |domain, k| {
        if (!domain.periodic) continue;
        const period = domain.span();
        var best = out[k];
        var best_gap = gapTo(best, box.min[k], box.max[k]);
        for ([_]f64{ -1, 1 }) |sign| {
            const candidate = out[k] + sign * period;
            const gap = gapTo(candidate, box.min[k], box.max[k]);
            if (gap < best_gap) {
                best = candidate;
                best_gap = gap;
            }
        }
        out[k] = best;
    }
    return out;
}

fn gapTo(x: f64, lo: f64, hi: f64) f64 {
    return @max(0, @max(lo - x, x - hi));
}

/// A coedge's image in the face's UV, relative to the point the winding is about.
const Image = struct {
    body: *const Body,
    surface: surfaces.Surface,
    box: geometry.Box2,
    edge: *const types.Edge,
    pcurve: geometry.PCurveRef,
    p: Vec2,

    /// The image at the edge's parameter `t`, less the point.
    fn at(self: Image, t: f64) Vec2 {
        const uv: Vec2 = if (!self.pcurve.isNone())
            self.body.geometry.pcurve(self.pcurve).eval(t)
        else switch (self.surface) {
            .plane => |plane| plane.project(self.body.geometry.curve(self.edge.curve).eval(t)),
            .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => unwrap(self.surface, self.box, self.surface.project(self.body.geometry.curve(self.edge.curve).eval(t), self.body.tol.approx, NEWTON_STEPS)),
        };
        return vec.sub2(uv, self.p);
    }

    /// What the image is, as far as its pieces' angles are certified: a line's (its
    /// pcurve, or a line on a plane), a conic's (a circle's or an ellipse's, on a plane or
    /// as a circle pcurve: an affine image of a circle in its parameter, its centre less
    /// the point), or sampled (free-form pcurves and curves, and projections onto curved
    /// surfaces, M5).
    fn shape(self: Image) Shape {
        if (!self.pcurve.isNone()) return switch (self.body.geometry.pcurve(self.pcurve)) {
            .line2 => .line,
            .circle2 => |c| .{ .conic = vec.sub2(c.c, self.p) },
            .nurbs2 => .sampled,
        };
        const plane = switch (self.surface) {
            .plane => |plane| plane,
            .cylinder, .cone, .sphere, .torus, .extrusion, .revolution, .nurbs => return .sampled,
        };
        return switch (self.body.geometry.curve(self.edge.curve)) {
            .line => .line,
            .circle => |c| .{ .conic = vec.sub2(plane.project(c.c), self.p) },
            .ellipse => |e| .{ .conic = vec.sub2(plane.project(e.c), self.p) },
            .nurbs => .sampled,
        };
    }
};

const Shape = union(enum) { line, conic: Vec2, sampled };

/// The angle the image sweeps about the origin from parameter `ta` (at `a`) to `tb` (at
/// `b`), halving the piece until its chord's angle is certified to be the piece's; null
/// when no halving within `MAX_DEPTH` certifies it, the origin on the image to rounding.
/// Each angle is measured the short way, in (−π, π], so a measure is off by a whole turn
/// exactly when the image it measures winds past a half turn (a disc's cap of two arcs,
/// the long one winding 2π − 0.2 about a point 0.76 inside the rim, measured −0.2: the
/// 2D chain fuzzer's find dg, 2026-11-22). The certificate, as the mesher's chords take
/// theirs (`mesh/chords.zig`), is a hull of the piece the origin lies outside of, exactly
/// (`orient2d`): the piece lies in it, the hull in a half-plane seen from the origin, so
/// the angle from its one end to its other is the chord's. A line's piece is its own
/// hull. A conic's piece of at most a quarter turn of its parameter lies in the triangle of
/// its ends and its end tangents' meeting point, the image of its middle moved out from
/// the centre by `1/cos` of half its span (an affine map keeps tangents' meetings). A
/// piece and both its halves under a quarter radian, the halves agreeing, held for a
/// circle's pieces and not for a thin ellipse's: from a point near one end of an ellipse
/// 12 to 1, a piece's ends and middle all lay one way while it went round the point, which
/// was put outside (the audit of 2026-11-22, kind 7, site 6). A free-form image keeps
/// that sampled rule until its pieces have hulls of their own (M5).
fn sweptAngle(image: Image, shape: Shape, ta: f64, tb: f64, a: Vec2, b: Vec2, depth: u8) ?f64 {
    const whole = angleBetween(a, b);
    const tm = ta + (tb - ta) / 2;
    const m = image.at(tm);
    switch (shape) {
        .line => if (outsideSegment(a, b)) return whole,
        .conic => |centre| if (@abs(tb - ta) <= CONIC_PIECE) {
            const meet = vec.addScaled2(centre, vec.sub2(m, centre), 1 / @cos((tb - ta) / 2));
            if (outsideTriangle(a, meet, b)) return whole;
        },
        .sampled => {
            const left = angleBetween(a, m);
            const right = angleBetween(m, b);
            const small = @abs(whole) <= PIECE_ANGLE and @abs(left) <= PIECE_ANGLE and @abs(right) <= PIECE_ANGLE;
            if (small and @abs(left + right - whole) <= AGREE) return whole;
        },
    }
    if (depth >= MAX_DEPTH) return null;
    const first = sweptAngle(image, shape, ta, tm, a, m, depth + 1) orelse return null;
    return first + (sweptAngle(image, shape, tm, tb, m, b, depth + 1) orelse return null);
}

/// Whether the origin lies off the segment from `a` to `b`, exactly.
fn outsideSegment(a: Vec2, b: Vec2) bool {
    const o: Vec2 = .{ 0, 0 };
    if (predicates.orient2d(a, b, o) != 0) return true;
    // On its line: off it past an end
    return vec.dot2(a, b) > 0;
}

/// Whether the origin lies outside the triangle `a`, `q`, `b` (on its boundary is not
/// outside), exactly; a flat triangle is its segment.
fn outsideTriangle(a: Vec2, q: Vec2, b: Vec2) bool {
    const o: Vec2 = .{ 0, 0 };
    const turn = predicates.orient2d(a, q, b);
    if (turn == 0) return outsideSegment(a, b) and outsideSegment(a, q) and outsideSegment(q, b);
    for ([_][2]Vec2{ .{ a, q }, .{ q, b }, .{ b, a } }) |side| {
        const s = predicates.orient2d(side[0], side[1], o);
        if (s != 0 and (s > 0) != (turn > 0)) return true;
    }
    return false;
}

/// The signed angle from `a` to `b` about the origin, in (−π, π], its sign exact: by the rounded
/// product alone two places opposite to rounding were half a turn apart the wrong way, though
/// the piece between them was certified, and the middle of a quarter ellipse's chord was outside
/// the ellipse.
fn angleBetween(a: Vec2, b: Vec2) f64 {
    return trig.atan2(predicates.orient2d(a, b, .{ 0, 0 }), vec.dot2(a, b));
}
