//! Where a line and a circle, and two circles, of one plane cross: the one owner of each, read
//! by the sketches' overlay (`sketch/overlay.zig`), the pieces a circle is cut into on a face
//! (`query/overlap.zig`'s `pieceMiddles`) and the distance of two arcs (`query/distance.zig`).
//! Whether they cross is the exact predicates' to say (D26, `math/predicates.zig`); this is
//! where, a construction, from terms no larger than the circle: a crossing is on both curves to
//! the rounding of their coordinates.
//!
//! A difference of two squares is taken as a product, `(r − x)(r + x)`, whose factors are
//! differences of the numbers given. As squares of a radius of 1e5 they lost all that tells two
//! circles a hundredth of a unit apart from one another: a crossing 1.96 zones off both at a
//! radius of 1e4, and a thousand zones off at 1e5, where the union and the intersection of two
//! discs a zone apart were each 800 zones times the radius too large, made and valid (find rb).
//! And a line's crossings are measured from the foot of the circle's centre, not from the
//! line's end: 1e4 off, half a millimetre of chord was a difference of two numbers that large,
//! and a small circle's crossing was 1.4 zones off it or refused.

const std = @import("std");
const vec = @import("../math/vec.zig");
const trig = @import("../math/trig.zig");

const Vec2 = vec.Vec2;

/// Half the chord a line `off` from the centre of a circle of radius `r` cuts from it; 0 where
/// it cuts none.
pub fn halfChord(r: f64, off: f64) f64 {
    return @sqrt(@max((r - off) * (r + off), 0));
}

/// The angle about its centre a circle of radius `r` lies within `reach` of a point `d` from the
/// centre for, to either side of the point's foot; null where it is nowhere or everywhere.
/// By one less its cosine: the cosine itself is 1 to rounding on a radius of
/// 1000 and a reach of 1e-5, and the stretch there was none.
pub fn angleWithin(r: f64, d: f64, reach: f64) ?f64 {
    const past = d - r;
    const versine = (reach - past) * (reach + past) / (2 * d * r);
    if (!(versine > 0 and versine < 2)) return null;
    return 2 * trig.atan2(@sqrt(versine), @sqrt(2 - versine));
}

/// The line through `a` and `b` about the circle of radius `r` about `c`: the centre's foot on
/// it, the unit vector along it from `a` to `b`, how far the foot lies from the centre, and half
/// the chord it cuts.
pub const LineCircle = struct {
    foot: Vec2,
    along: Vec2,
    off: f64,
    half: f64,

    /// The foot stands `off` from the centre square to the line, read from the line's end nearer
    /// the centre: the turn of the centre about the line over its length is out by the rounding
    /// of how far that end is, however short the line.
    pub fn of(a: Vec2, b: Vec2, c: Vec2, r: f64) LineCircle {
        const d = vec.sub2(b, a);
        const length = vec.length2(d);
        const along = vec.scale2(d, 1 / length);
        const near = if (vec.distance2(a, c) <= vec.distance2(b, c)) a else b;
        const off = vec.cross2(along, vec.sub2(c, near));
        return .{ .foot = vec.addScaled2(c, vec.perp2(along), -off), .along = along, .off = @abs(off), .half = halfChord(r, off) };
    }

    /// The two crossings, the one nearer the line's start first.
    pub fn crossings(self: LineCircle) [2]Vec2 {
        return .{ vec.addScaled2(self.foot, self.along, -self.half), vec.addScaled2(self.foot, self.along, self.half) };
    }
};

/// The common chord of two crossing circles of radii `r1` and `r2`, their centres `dist` apart:
/// how far along from the middle of the centres, towards the second, its line stands, and half
/// its length. Swapping the circles negates the one, to the bit, and keeps the other. Not from
/// one of the centres: of two circles of 1e5 a zone apart it may stand as far as their radius
/// from both.
pub const CommonChord = struct {
    from_middle: f64,
    half: f64,

    pub fn of(r1: f64, r2: f64, dist: f64) CommonChord {
        const sum = r1 + r2;
        const diff = r1 - r2;
        return .{
            .from_middle = diff / dist * sum / 2,
            .half = @sqrt(@max(((sum - dist) * (sum + dist)) * ((dist - diff) * (dist + diff)), 0)) / (2 * dist),
        };
    }
};
