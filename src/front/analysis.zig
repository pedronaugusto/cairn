//! What only a quest's conditions as a whole show, decided where it can be.
//! A condition is a formula over atoms: a bool fact, a `one of` holding a
//! value, a set holding an item, the quest's own stages. Each atom moves only
//! as the story's effects can move it (the game's facts and another quest's
//! stages any way they may), and anything else a condition reads (a number,
//! a query, a builtin) is an atom free to be either, so what depends on it is
//! never decided but left unknown, and never reported. Over the atoms:
//!
//! - two endings that can hold together, which would end the quest twice;
//! - a quest that can get stuck: a state the story can reach from which no
//!   outcome or failure can ever be, reported with the way there;
//! - a stage nothing can make reachable;
//! - stages whose conditions read each other round through a live stage,
//!   which could keep each other changing for ever.
//!
//! The model counts the story's effects as able to happen at any time, in any
//! order; a host's own writes are the game's facts'. Past its bounds (atoms,
//! states) a quest is left unknown.

const std = @import("std");
const expect = @import("shakedown").expect;
const riverrun = @import("riverrun-compiler");

const check = riverrun.check;
const sym = check.symbols;
const ast = riverrun.syntax.ast;
const Span = riverrun.syntax.Span;

/// The most atoms a quest's conditions are decided over.
pub const max_atoms = 64;
/// The most values a formula holds at once as it is worked out: a condition nested deeper is left unknown.
pub const max_depth = 64;
/// The most atoms two endings are tried together over.
pub const max_together = 20;
/// The most states a quest's model explores before it is left unknown.
pub const max_states = 1 << 15;

pub const Atom = union(enum) {
    flag: sym.FactId,
    /// A `one of` holds a value, of the `of` it has: one of them at a time, and always one.
    is: struct { fact: sym.FactId, value: u16, of: u16 },
    has: struct { fact: sym.FactId, item: u16 },
    /// Anything else a condition reads: free to be either.
    free: *const ast.Expr,

    fn eql(a: Atom, b: Atom) bool {
        return switch (a) {
            .flag => |f| b == .flag and b.flag.eql(f),
            .is => |x| b == .is and b.is.fact.eql(x.fact) and b.is.value == x.value,
            .has => |x| b == .has and b.has.fact.eql(x.fact) and b.has.item == x.item,
            .free => false,
        };
    }
};

/// A condition in postfix over atoms.
pub const Op = union(enum) { atom: u8, not, both, either, yes, no };

pub const Formula = []const Op;

/// The atoms one quest's conditions are over, each once (but a free one).
pub const Atoms = struct {
    list: std.ArrayList(Atom) = .empty,

    fn index(a: *Atoms, arena: std.mem.Allocator, atom: Atom) error{ OutOfMemory, TooMany }!u8 {
        for (a.list.items, 0..) |had, i| if (had.eql(atom)) return @intCast(i); // safe: at most max_atoms
        if (a.list.items.len == max_atoms) return error.TooMany;
        try a.list.append(arena, atom);
        return @intCast(a.list.items.len - 1); // safe: at most max_atoms
    }
};

/// The atoms that say which value the fact of atom `i` holds, itself among them, as bits; none where it says no such
/// thing. At most one of them is true.
pub fn valuesOf(atoms: []const Atom, i: usize) u64 {
    if (atoms[i] != .is) return 0;
    var bits: u64 = 0;
    for (atoms, 0..) |x, k| if (x == .is and x.is.fact.eql(atoms[i].is.fact)) {
        bits |= @as(u64, 1) << @intCast(k); // safe: an atom is below max_atoms
    };
    return bits;
}

/// `e`, typed by the checker, as a formula over `atoms`; error.TooMany past max_atoms, or past the max_depth a formula
/// is worked out within.
pub fn formula(arena: std.mem.Allocator, checked: *const check.Checked, atoms: *Atoms, e: *const ast.Expr) error{ OutOfMemory, TooMany }!Formula {
    var out: std.ArrayList(Op) = .empty;
    try into(arena, checked, atoms, e, &out);
    if (depth(out.items) > max_depth) return error.TooMany;
    return out.items;
}

// How many values `f` holds at once, at most, as `holds` works it out.
fn depth(f: Formula) usize {
    var n: usize = 0;
    var most: usize = 0;
    for (f) |op| switch (op) {
        .atom, .yes, .no => {
            n += 1;
            most = @max(most, n);
        },
        .not => {},
        .both, .either => n -= 1,
    };
    return most;
}

fn into(arena: std.mem.Allocator, checked: *const check.Checked, atoms: *Atoms, e: *const ast.Expr, out: *std.ArrayList(Op)) error{ OutOfMemory, TooMany }!void {
    switch (e.kind) {
        .boolean => |b| return out.append(arena, if (b) .yes else .no),
        .not => |inner| {
            try into(arena, checked, atoms, inner, out);
            return out.append(arena, .not);
        },
        .binary => |b| switch (b.op) {
            .@"and", .@"or" => {
                try into(arena, checked, atoms, b.lhs, out);
                try into(arena, checked, atoms, b.rhs, out);
                return out.append(arena, if (b.op == .@"and") .both else .either);
            },
            .eq, .ne, .has, .hasnt => if (try compared(arena, checked, atoms, b.op, b.lhs, b.rhs)) |i| {
                try out.append(arena, .{ .atom = i });
                if (b.op == .ne or b.op == .hasnt) try out.append(arena, .not);
                return;
            },
            else => {},
        },
        .name => {
            // a condition by its name asks what it is made of
            if (named(checked, e)) |when| return into(arena, checked, atoms, when, out);
            if (factOf(checked, e)) |f| if (checked.facts[f.raw()].type == .boolean) {
                return out.append(arena, .{ .atom = try atoms.index(arena, .{ .flag = f }) });
            };
        },
        else => {},
    }
    // what cannot be decided here is free
    if (constant(checked, e)) |b| return out.append(arena, if (b) .yes else .no);
    try out.append(arena, .{ .atom = try atoms.index(arena, .{ .free = e }) });
}

/// What the condition `e` names is made of, where it names one. riverrun refuses a condition that comes back to itself,
/// and one made of others too deep.
pub fn named(checked: *const check.Checked, e: *const ast.Expr) ?*const ast.Expr {
    const t = checked.exprs.get(e) orelse return null;
    const ref = t.ref orelse return null;
    return if (ref == .condition) checked.conditions[ref.condition.raw()].when else null;
}

// A bool constant, where `e` names one.
fn constant(checked: *const check.Checked, e: *const ast.Expr) ?bool {
    const t = checked.exprs.get(e) orelse return null;
    const ref = t.ref orelse return null;
    if (ref != .constant) return null;
    const k = checked.consts[ref.constant.raw()].value;
    return if (k == .boolean) k.boolean else null;
}

// The fact `e` reads as it is: a plain fact, a section's own, or a role.
fn factOf(checked: *const check.Checked, e: *const ast.Expr) ?sym.FactId {
    const t = checked.exprs.get(e) orelse return null;
    const ref = t.ref orelse return null;
    return switch (ref) {
        .fact => |f| f,
        .own => |f| f,
        .role => |f| f,
        else => null,
    };
}

fn valueOf(checked: *const check.Checked, e: *const ast.Expr) ?u16 {
    const t = checked.exprs.get(e) orelse return null;
    const ref = t.ref orelse return null;
    return if (ref == .value) ref.value.index else null;
}

// `fact = value`, `fact has item` and their mirrors, as one atom; null for any other comparison.
fn compared(arena: std.mem.Allocator, checked: *const check.Checked, atoms: *Atoms, op: ast.Expr.Op, lhs: *const ast.Expr, rhs: *const ast.Expr) error{ OutOfMemory, TooMany }!?u8 {
    if (op == .has or op == .hasnt) {
        const f = factOf(checked, lhs) orelse return null;
        const item = valueOf(checked, rhs) orelse return null;
        return try atoms.index(arena, .{ .has = .{ .fact = f, .item = item } });
    }
    const f, const other = if (factOf(checked, lhs)) |f| .{ f, rhs } else if (factOf(checked, rhs)) |f| .{ f, lhs } else return null;
    const values = switch (checked.facts[f.raw()].type) {
        .one_of => |e| checked.enums[e.raw()].values,
        else => return null,
    };
    const v = valueOf(checked, other) orelse return null;
    return try atoms.index(arena, .{ .is = .{ .fact = f, .value = v, .of = @intCast(values.len) } }); // safe: an enumeration holds at most max_items
}

/// Whether `f`, which `formula` gave, holds where atom `i` is bit `i` of `bits`.
pub fn holds(f: Formula, bits: u64) bool {
    var stack: [max_depth]bool = undefined;
    var n: usize = 0;
    for (f) |op| switch (op) {
        .atom => |i| {
            stack[n] = bits & (@as(u64, 1) << @intCast(i)) != 0; // safe: an atom is below max_atoms
            n += 1;
        },
        .yes, .no => {
            stack[n] = op == .yes;
            n += 1;
        },
        .not => stack[n - 1] = !stack[n - 1],
        .both, .either => {
            n -= 1;
            stack[n - 1] = if (op == .both) stack[n - 1] and stack[n] else stack[n - 1] or stack[n];
        },
    };
    return n == 1 and stack[0];
}

/// The atoms a formula reads, as bits.
pub fn reads(f: Formula) u64 {
    var bits: u64 = 0;
    for (f) |op| if (op == .atom) {
        bits |= @as(u64, 1) << @intCast(op.atom); // safe: an atom is below max_atoms
    };
    return bits;
}

// ---------------------------------------------------------------- how the story moves an atom

/// How an atom can move: up (become true), down, each with where the story does it first.
pub const Ways = struct { up: ?Span = null, down: ?Span = null };

/// Every effect of the story, by the fact it writes.
pub const Effects = struct {
    list: std.ArrayList(Effect) = .empty,
    /// By fact: where its effects are in `list`.
    of_fact: std.AutoHashMapUnmanaged(sym.FactId, std.ArrayList(u32)) = .empty,

    pub const Effect = struct {
        fact: sym.FactId,
        what: union(enum) { value: u16, flag: bool, add: u16, remove: u16, any },
        span: Span,
    };

    /// The effects of every section and part of `checked`.
    pub fn of(arena: std.mem.Allocator, checked: *const check.Checked) error{OutOfMemory}!Effects {
        var e: Effects = .{};
        for (checked.sections) |s| {
            try e.body(arena, checked, s, s.node.body);
            for (s.node.subsections) |p| try e.body(arena, checked, s, p.body);
        }
        return e;
    }

    fn body(e: *Effects, arena: std.mem.Allocator, checked: *const check.Checked, s: sym.Section, stmts: []const ast.Stmt) error{OutOfMemory}!void {
        for (stmts) |*st| switch (st.kind) {
            .line => |l| try e.body(arena, checked, s, l.effects),
            .choice => |ch| try e.body(arena, checked, s, ch.body),
            .cond => |k| {
                try e.body(arena, checked, s, k.body);
                try e.body(arena, checked, s, k.otherwise);
            },
            .gather => |g| if (g.then) |then| try e.body(arena, checked, s, then[0..1]),
            .effect => |*eff| try e.effect(arena, checked, eff, st.span),
            .broken => |b| {
                // what the refused effect writes is not known, only the fact it names
                if (b.writes) |n| if (try written(arena, checked, s, n.text)) |f| try e.add(arena, .{ .fact = f, .what = .any, .span = st.span });
                try e.body(arena, checked, s, b.body);
            },
            .flow, .flow_if => {},
        };
    }

    // The fact an effect of section `s` names: its own first, then its module's and the root's.
    fn written(arena: std.mem.Allocator, checked: *const check.Checked, s: sym.Section, name: []const u8) error{OutOfMemory}!?sym.FactId {
        const own = checked.value_names.map.get(.{ .module = s.module, .name = try arena.print("{s}.{s}", .{ s.name, name }) });
        const found = own orelse checked.value_names.find(s.module, name) orelse return null;
        return if (found == .fact) found.fact else null;
    }

    fn effect(e: *Effects, arena: std.mem.Allocator, checked: *const check.Checked, eff: *const ast.Effect, span: Span) error{OutOfMemory}!void {
        const name, const what: @FieldType(Effect, "what") = switch (eff.*) {
            .set => |*x| .{ &x.fact, if (valueOf(checked, &x.value)) |v| .{ .value = v } else if (x.value.kind == .boolean) .{ .flag = x.value.kind.boolean } else .any },
            .add => |*x| .{ &x.fact, if (valueOf(checked, &x.amount)) |v| .{ .add = v } else .any },
            .remove => |*x| .{ &x.fact, if (valueOf(checked, &x.amount)) |v| .{ .remove = v } else .any },
            .call => return,
        };
        const ref = checked.names.get(name) orelse return;
        const fact = switch (ref) {
            .fact, .own => |f| f,
            else => return,
        };
        try e.add(arena, .{ .fact = fact, .what = what, .span = span });
    }

    fn add(e: *Effects, arena: std.mem.Allocator, x: Effect) error{OutOfMemory}!void {
        const gop = try e.of_fact.getOrPut(arena, x.fact);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(arena, @intCast(e.list.items.len)); // safe: effects are fewer than a u32
        try e.list.append(arena, x);
    }

    /// How the story can move atom `i` of `atoms`: for a fact the game writes, any way it can go. A `one of` leaves
    /// a value either for another atom's, as that one moves up, or, moving down, for one no atom says.
    pub fn ways(e: *const Effects, checked: *const check.Checked, atoms: []const Atom, i: usize) Ways {
        const atom = atoms[i];
        const unsaid = atom != .is or @popCount(valuesOf(atoms, i)) < atom.is.of;
        const fact = switch (atom) {
            .flag => |f| f,
            .is => |x| x.fact,
            .has => |x| x.fact,
            .free => |x| return .{ .up = x.span, .down = x.span },
        };
        const f = checked.facts[fact.raw()];
        if (f.game) return .{ .up = f.span, .down = if (unsaid) f.span else null };
        var w: Ways = .{};
        const mine = if (e.of_fact.get(fact)) |l| l.items else &.{};
        for (mine) |at| {
            const x = e.list.items[at];
            const up, const down = switch (atom) {
                .flag => switch (x.what) {
                    .flag => |b| .{ b, !b },
                    else => .{ true, true },
                },
                .is => |want| switch (x.what) {
                    .value => |v| .{ v == want.value, !says(atoms, want.fact, v) },
                    else => .{ true, unsaid },
                },
                .has => |want| switch (x.what) {
                    .add => |v| .{ v == want.item, false },
                    .remove => |v| .{ false, v == want.item },
                    .any => .{ true, true },
                    else => .{ false, false },
                },
                .free => unreachable, // unreachable: returned above
            };
            if (up and w.up == null) w.up = x.span;
            if (down and w.down == null) w.down = x.span;
        }
        return w;
    }

    // Whether an atom says `fact` holds its value `v`.
    fn says(atoms: []const Atom, fact: sym.FactId, v: u16) bool {
        for (atoms) |x| if (x == .is and x.is.fact.eql(fact) and x.is.value == v) return true;
        return false;
    }
};

// ---------------------------------------------------------------- endings together

/// Whether `a` and `b` can hold at once, over any values the facts can hold: `.yes` only where neither reads a free
/// atom.
pub fn together(atoms: []const Atom, a: Formula, b: Formula) enum { yes, no, unknown } {
    const used = reads(a) | reads(b);
    if (@popCount(used) > max_together) return .unknown;
    var free = false;
    for (atoms, 0..) |x, i| if (used & (@as(u64, 1) << @intCast(i)) != 0 and x == .free) {
        free = true; // safe: an atom is below max_atoms
    };
    // the atoms used of each `one of`, and whether they say every value it has
    var facts: [max_together]struct { atoms: u64, whole: bool } = undefined;
    var n: usize = 0;
    for (atoms, 0..) |x, i| if (x == .is) {
        const mine = valuesOf(atoms, i) & used;
        if (mine == 0 or @ctz(mine) != i) continue;
        facts[n] = .{ .atoms = mine, .whole = @popCount(mine) == x.is.of };
        n += 1;
    };
    // every assignment of the atoms used, spread over their bits
    var sub: u64 = 0;
    while (true) {
        const can = for (facts[0..n]) |f| {
            const said = @popCount(sub & f.atoms);
            if (said > 1 or (said == 0 and f.whole)) break false;
        } else true;
        if (can and holds(a, sub) and holds(b, sub)) return if (free) .unknown else .yes;
        sub = (sub -% used) & used;
        if (sub == 0) return .no;
    }
}

test "a formula over a quest's atoms holds as its condition would" {
    const f: Formula = &.{ .{ .atom = 0 }, .{ .atom = 1 }, .not, .both };
    try std.testing.expect(holds(f, 0b01));
    try std.testing.expect(!holds(f, 0b11));
    try expect.equal(@as(u64, 0b11), reads(f));
    const atoms = [_]Atom{ .{ .flag = .fromRaw(0) }, .{ .flag = .fromRaw(1) } };
    const g: Formula = &.{ .{ .atom = 1 }, .{ .atom = 0 }, .both };
    try std.testing.expect(together(&atoms, f, g) == .no);
    try std.testing.expect(together(&atoms, f, &.{.{ .atom = 0 }}) == .yes);
}

test "a `one of` holds one of its values, and never none of them" {
    const is_first: Formula = &.{.{ .atom = 0 }};
    const is_second: Formula = &.{.{ .atom = 1 }};
    const not_first: Formula = &.{ .{ .atom = 0 }, .not };
    const not_second: Formula = &.{ .{ .atom = 1 }, .not };
    const two = [_]Atom{ .{ .is = .{ .fact = .fromRaw(0), .value = 0, .of = 2 } }, .{ .is = .{ .fact = .fromRaw(0), .value = 1, .of = 2 } } };
    try std.testing.expect(together(&two, is_first, is_second) == .no);
    try std.testing.expect(together(&two, not_first, not_second) == .no);
    try std.testing.expect(together(&two, is_first, not_second) == .yes);
    const three = [_]Atom{ .{ .is = .{ .fact = .fromRaw(0), .value = 0, .of = 3 } }, .{ .is = .{ .fact = .fromRaw(0), .value = 1, .of = 3 } } };
    try std.testing.expect(together(&three, is_first, is_second) == .no);
    try std.testing.expect(together(&three, not_first, not_second) == .yes);
}
