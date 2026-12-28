//! The graph of a checked story's quests, and how it is made: from what
//! `read` makes of the quests, what `reads` finds in their conditions and
//! where the story's effects set what those read.

const std = @import("std");
const riverrun = @import("riverrun-compiler");
const cairn = @import("cairn");
const read_ = @import("../read.zig");
const reads_ = @import("../reads.zig");
const analysis = @import("../analysis.zig");

const check = riverrun.check;
const sym = check.symbols;
const Span = riverrun.syntax.Span;

pub const Graph = struct {
    quests: []const Quest,
    /// Quest by quest and stage by stage, by the stage each goes to: what it comes after, then what it reads.
    edges: []const Edge,
    /// What the stages read that is no stage, in the order it is first read.
    drivers: []const Driver,
};

pub const Quest = struct {
    /// As the story names it from outside its file: `errand`, `fair.errand`.
    name: []const u8,
    section: sym.SectionId,
    repeat: bool,
    starts_itself: bool,
    /// Its own in the order written, then those it inherits.
    stages: []const Stage,
    /// Its heading's name, where it is written.
    span: Span,
};

pub const Stage = struct {
    /// Within its quest: `taken`.
    name: []const u8,
    kind: cairn.block.Kind,
    live: bool,
    optional: bool,
    /// Written in shared rules.
    inherited: bool,
    /// A quest that starts itself starts once this is reached.
    starts: bool,
    /// The fact that is true once it is reached.
    fact: sym.FactId,
    /// Its part's name, where it is written.
    span: Span,
};

/// A stage, by its quest's place in the graph and its own in the quest.
pub const StageRef = struct { quest: u32, stage: u8 };

/// From one stage to another that comes after it or reads it.
pub const Edge = struct {
    from: StageRef,
    to: StageRef,
    how: How,

    pub const How = enum {
        /// `[after a]`: how the quest is told in order. It keeps nothing from being reached.
        after,
        /// The condition reads the stage by its name.
        reads,
        /// `reached(a)`
        reached,
        /// `since(a, fact)`
        since,
        /// `before(a, b)`
        before,
    };
};

/// Something of the story or of the game the stages' conditions read.
pub const Driver = struct {
    /// As the story names it from outside its file: `took_needles`, `fair.count`.
    name: []const u8,
    what: reads_.What,
    /// The game writes the fact, or answers the query: what sets it is not in the story.
    game: bool,
    /// The stages that read it, each once.
    read_by: []const StageRef,
    /// Where the story's effects set it, each section or part once.
    set_in: []const Place,
};

/// A section or a part of one that sets a driver.
pub const Place = struct {
    /// As the story names it from outside its file: `stall`, `stall.ask`.
    name: []const u8,
    section: sym.SectionId,
    part: ?u16,
    /// Where the first effect there that sets it is written.
    span: Span,
    /// The stages the part is, where it is a quest's or shared rules': none for a scene's.
    stages: []const StageRef,
};

/// The graph of `checked`'s quests, held in `arena`; it borrows the story's names. A story with errors in it has one
/// too: what the checker could not follow is not in it.
pub fn of(arena: std.mem.Allocator, checked: *const check.Checked) error{OutOfMemory}!Graph {
    var b: Builder = .{ .a = arena, .checked = checked, .read = try read_.read(arena, checked), .effects = try .of(arena, checked) };
    return b.build();
}

const Making = struct { name: []const u8, what: reads_.What, game: bool, read_by: std.ArrayList(StageRef) = .empty };

const Builder = struct {
    a: std.mem.Allocator,
    checked: *const check.Checked,
    read: read_.Read,
    effects: analysis.Effects,
    /// By the fact each is, every quest's stages.
    by_fact: std.AutoHashMapUnmanaged(sym.FactId, StageRef) = .empty,
    /// By the part each is written as: shared rules' are every quest's that inherits them.
    by_part: std.AutoHashMapUnmanaged(sym.PartRef, std.ArrayList(StageRef)) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    drivers: std.ArrayList(Making) = .empty,
    by_what: std.AutoHashMapUnmanaged(reads_.What, u32) = .empty,

    fn build(b: *Builder) error{OutOfMemory}!Graph {
        const quests = try b.a.alloc(Quest, b.read.quests.len);
        for (quests, b.read.quests, 0..) |*out, q, i| out.* = try b.quest(q, @intCast(i)); // safe: sections number at most a u16
        for (b.read.quests, 0..) |q, i| for (q.stages, 0..) |st, k| {
            try b.into(st, .{ .quest = @intCast(i), .stage = @intCast(k) }); // safe: at most max_stages
        };
        const drivers = try b.a.alloc(Driver, b.drivers.items.len);
        for (drivers, b.drivers.items) |*out, d| out.* = .{ .name = d.name, .what = d.what, .game = d.game, .read_by = d.read_by.items, .set_in = try b.places(d.what) };
        return .{ .quests = quests, .edges = b.edges.items, .drivers = drivers };
    }

    fn quest(b: *Builder, q: read_.Quest, index: u32) error{OutOfMemory}!Quest {
        const s = b.checked.sections[q.section.raw()];
        const stages = try b.a.alloc(Stage, q.stages.len);
        for (stages, q.stages, 0..) |*out, st, k| {
            const inherited = !st.owner.eql(q.section);
            out.* = .{
                .name = st.name,
                .kind = st.kind,
                .live = st.live,
                .optional = st.optional,
                .inherited = inherited,
                .starts = q.starts_itself and !inherited and st.after.len == 0 and st.kind != .given_up,
                .fact = st.fact,
                .span = st.node.name.span,
            };
            const ref: StageRef = .{ .quest = index, .stage = @intCast(k) }; // safe: at most max_stages
            try b.by_fact.put(b.a, st.fact, ref);
            const gop = try b.by_part.getOrPut(b.a, .{ .section = st.owner, .index = st.index });
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(b.a, ref);
        }
        return .{ .name = try b.named(s.module, s.name), .section = q.section, .repeat = q.repeat, .starts_itself = q.starts_itself, .stages = stages, .span = s.node.name.span };
    }

    // What comes to one stage: those it is after, those its condition reads, and what else that reads.
    fn into(b: *Builder, st: read_.Stage, to: StageRef) error{OutOfMemory}!void {
        for (st.after) |k| try b.edges.append(b.a, .{ .from = .{ .quest = to.quest, .stage = k }, .to = to, .how = .after });
        const when = if (st.node.when) |*w| w else return;
        for (try reads_.of(b.a, b.checked, when)) |r| {
            if (r.what == .fact) {
                if (b.by_fact.get(r.what.fact)) |from| {
                    const how: Edge.How = switch (r.through) {
                        .itself => .reads,
                        .reached => .reached,
                        .since => .since,
                        .before => .before,
                    };
                    try b.edges.append(b.a, .{ .from = from, .to = to, .how = how });
                    continue;
                }
                // a role is what the quest is given as it starts, and moves no more
                if (b.checked.facts[r.what.fact.raw()].role) continue;
            }
            try b.driver(r.what, to);
        }
    }

    fn driver(b: *Builder, what: reads_.What, by: StageRef) error{OutOfMemory}!void {
        const gop = try b.by_what.getOrPut(b.a, what);
        if (!gop.found_existing) {
            gop.value_ptr.* = @intCast(b.drivers.items.len); // safe: facts, queries and visits are each numbered in 16 bits
            try b.drivers.append(b.a, switch (what) {
                .fact => |f| .{ .name = try b.named(b.checked.facts[f.raw()].module, b.checked.facts[f.raw()].name), .what = what, .game = b.checked.facts[f.raw()].game },
                .query => |x| .{ .name = try b.named(b.checked.externs[x.raw()].module, b.checked.externs[x.raw()].name), .what = what, .game = true },
                .visits => |v| .{ .name = try b.visited(v), .what = what, .game = false },
            });
        }
        const list = &b.drivers.items[gop.value_ptr.*].read_by;
        // a stage's reads come together
        if (list.items.len > 0 and std.meta.eql(list.items[list.items.len - 1], by)) return;
        try list.append(b.a, by);
    }

    fn places(b: *Builder, what: reads_.What) error{OutOfMemory}![]const Place {
        if (what != .fact) return &.{};
        const list = b.effects.of_fact.get(what.fact) orelse return &.{};
        var out: std.ArrayList(Place) = .empty;
        next: for (list.items) |at| {
            const e = b.effects.list.items[at];
            for (out.items) |had| if (had.section.eql(e.section) and had.part == e.part) continue :next;
            const stages: []const StageRef = if (e.part) |k| (if (b.by_part.get(.{ .section = e.section, .index = k })) |l| l.items else &.{}) else &.{};
            try out.append(b.a, .{ .name = try b.place(e.section, e.part), .section = e.section, .part = e.part, .span = e.span, .stages = stages });
        }
        return out.items;
    }

    fn place(b: *Builder, section: sym.SectionId, part: ?u16) error{OutOfMemory}![]const u8 {
        const s = b.checked.sections[section.raw()];
        const name = try b.named(s.module, s.name);
        return if (part) |k| b.a.print("{s}.{s}", .{ name, s.parts[k].name }) else name;
    }

    fn visited(b: *Builder, v: sym.VisitId) error{OutOfMemory}![]const u8 {
        return switch (b.checked.visits[v.raw()].of) {
            .section => |s| b.place(s, null),
            .part => |p| b.place(p.section, p.index),
            .label => |l| b.a.print("{s}.{s}", .{ try b.place(b.checked.labels[l.raw()].section, b.checked.labels[l.raw()].part), b.checked.labels[l.raw()].name }),
        };
    }

    // The root module has no name.
    fn named(b: *Builder, module: sym.ModuleId, name: []const u8) error{OutOfMemory}![]const u8 {
        const m = b.checked.modules[module.raw()];
        return if (m.len == 0) name else b.a.print("{s}.{s}", .{ m, name });
    }
};
