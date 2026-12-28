//! The plan cairn's block holds, in the compiled story's ids: each stage's
//! condition compiled into the story's terms (a shared stage once, for every
//! quest that inherits it), its activation keys made the story's things, what
//! each of cairn's builtin calls reads, and the dependency index.

const std = @import("std");
const riverrun = @import("riverrun-compiler");
const runtime = @import("riverrun");
const cairn = @import("cairn");
const read_ = @import("read.zig");
const written = @import("written.zig");

const compile_ = riverrun.compile;
const Compiler = compile_.Compiler;
const sym = riverrun.check.symbols;
const ast = riverrun.syntax.ast;
const block = cairn.block;
const Term = runtime.story.Term;
const Error = Compiler.Error;

/// `r`'s quests as cairn's block keeps them.
pub fn plan(c: *Compiler, r: read_.Read) Error!block.Plan {
    var e: Emitter = .{ .c = c };
    const quests = try c.arena.alloc(block.Quest, r.quests.len);
    for (quests, r.quests, 0..) |*out, q, i| out.* = try e.quest(q, @intCast(i)); // safe: at most max_quests
    const calls = try e.calls(r);
    return .{ .quests = quests, .calls = calls, .readers = try e.readers(quests, calls) };
}

const Emitter = struct {
    c: *Compiler,
    /// Each condition compiled once, by the part it is written on.
    conditions: std.AutoHashMapUnmanaged(*const ast.Subsection, block.Range) = .empty,
    /// The quest and stage each of a quest's own parts is, by the section it compiles to.
    parts: std.AutoHashMapUnmanaged(u32, block.StageRef) = .empty,

    fn fact(e: *const Emitter, id: sym.FactId) u16 {
        return e.c.fact(id).raw();
    }

    fn quest(e: *Emitter, q: read_.Quest, index: u24) Error!block.Quest {
        const a = e.c.arena;
        const roles = try a.alloc(u16, q.roles.len);
        for (roles, q.roles) |*out, f| out.* = e.fact(f);
        const stages = try a.alloc(block.Stage, q.stages.len);
        for (stages, q.stages, 0..) |*out, st, k| {
            out.* = try e.stage(st);
            out.inherited = !st.owner.eql(q.section);
            if (st.owner.eql(q.section)) try e.parts.put(a, out.section, .{ .quest = index, .stage = @intCast(k) }); // safe: at most max_stages
        }
        return .{
            .section = e.c.section(q.section).raw(),
            .repeat = q.repeat,
            .starts_itself = q.starts_itself,
            .status = e.fact(q.status),
            .current = if (q.current) |f| e.fact(f) else block.none16,
            .count = if (q.count) |f| e.fact(f) else block.none16,
            .roles = roles,
            .stages = stages,
            .fresh = try e.fresh(q),
        };
    }

    // What a quest that runs once has of its own that starts anew when it is taken again: its stages, what it keeps for
    // itself and what the story declares in it. A clock never goes back, a moment is over by then, its roles are given
    // anew, and a store clears no fact kept per thing.
    fn fresh(e: *Emitter, q: read_.Quest) Error![]const u16 {
        if (q.repeat) return &.{};
        var out: std.ArrayList(u16) = .empty;
        for (e.c.checked.facts, 0..) |f, i| {
            const by = f.by orelse continue;
            if (!by.eql(q.section) or !f.within or f.role or f.clock or f.moment or f.key != null) continue;
            try out.append(e.c.arena, e.fact(sym.idOf(sym.FactId, i)));
        }
        return out.items;
    }

    fn stage(e: *Emitter, st: read_.Stage) Error!block.Stage {
        const a = e.c.arena;
        const roles = try a.alloc(block.RoleRead, st.roles.len);
        for (roles, st.roles) |*out, x| out.* = .{ .fact = e.fact(x.fact), .role = x.role };
        return .{
            .section = (e.c.part(.{ .section = st.owner, .index = st.index }) orelse unreachable).raw(), // unreachable: a registered kind's parts compile to sections
            .fact = e.fact(st.fact),
            .when = try e.condition(st.node),
            .kind = st.kind,
            .live = st.live,
            .optional = st.optional,
            .after = st.after,
            .active = try e.keys(st.active),
            .keeps = try e.keys(st.keeps),
            .roles = roles,
        };
    }

    fn condition(e: *Emitter, p: *const ast.Subsection) Error!block.Range {
        if (e.conditions.get(p)) |r| return r;
        // cairn's reader refuses every other stage with no condition
        const w = if (p.when) |*w| w else return .{ .start = 0, .len = 0 };
        const r = try compile_.condition(e.c, w);
        const out: block.Range = .{ .start = r.start, .len = r.len };
        try e.conditions.put(e.c.arena, p, out);
        return out;
    }

    // Activation keys as the story's things of the kind `activation`, which the host resolves to its handles.
    fn keys(e: *Emitter, names: []const []const u8) Error![]const u32 {
        if (names.len == 0) return &.{};
        const kind = try e.c.b.refKind(written.activation);
        const out = try e.c.arena.alloc(u32, names.len);
        for (out, names) |*o, n| o.* = try e.c.b.thing(kind, n);
        return out;
    }

    // What each of the story's builtin calls reads, where it is cairn's: by the stage its part is and the fact the
    // quest keeps for it.
    fn calls(e: *Emitter, r: read_.Read) Error![]const block.Call {
        const b = e.c.b;
        const out = try e.c.arena.alloc(block.Call, b.builtins.items.len);
        for (out, b.builtins.items) |*o, call| {
            o.* = .none;
            if (!std.mem.eql(u8, str(b, call.kind), written.quest)) continue;
            const args = b.builtin_args.items[call.args.start..][0..call.args.len];
            const at = e.parts.get(args[0]) orelse continue;
            const q = r.quests[at.quest];
            if (std.mem.eql(u8, str(b, call.name), "since")) {
                for (q.calls) |x| if (x.what == .since and x.a == at.stage and e.fact(x.fact.?) == args[1]) {
                    o.* = .{ .since = .{ .quest = at.quest, .stage = at.stage, .fact = @intCast(args[1]), .record = e.fact(x.record) } }; // safe: a fact id is a u16
                };
            } else if (std.mem.eql(u8, str(b, call.name), "reached")) {
                o.* = .{ .reached = .{ .quest = at.quest, .stage = at.stage } };
            } else {
                const other = e.parts.get(args[1]) orelse continue;
                for (q.calls) |x| if (x.what == .before and x.a == at.stage and x.b == other.stage) {
                    o.* = .{ .before = .{ .quest = at.quest, .a = at.stage, .b = other.stage, .latch = e.fact(x.record) } };
                };
            }
        }
        return out;
    }

    fn str(b: *const runtime.story.Builder, s: runtime.story.format.Str) []const u8 {
        return b.names.items[s.offset..][0..s.len];
    }

    // For each fact, the stages whose conditions read it: a compressed sparse array, counted then filled.
    fn readers(e: *Emitter, quests: []const block.Quest, made: []const block.Call) Error!block.Readers {
        const a = e.c.arena;
        const facts = e.c.b.facts.items.len;
        const starts = try a.alloc(u32, facts + 1);
        @memset(starts, 0);
        const seen = try a.alloc(u32, facts);
        @memset(seen, 0);
        var index: Index = .{ .e = e, .quests = quests, .calls = made, .seen = seen, .at = starts };
        for (quests) |q| for (q.stages) |st| index.stage(st);
        var total: u32 = 0;
        for (starts) |*s| {
            const n = s.*;
            s.* = total;
            total += n;
        }
        const stages = try a.alloc(block.StageRef, total);
        index.at = try a.dupe(u32, starts);
        index.out = stages;
        for (quests, 0..) |q, i| for (q.stages, 0..) |st, k| {
            index.ref = .{ .quest = @intCast(i), .stage = @intCast(k) }; // safe: at most max_quests, max_stages
            index.stage(st);
        };
        return .{ .starts = starts, .stages = stages };
    }
};

// The dependency index as it is counted, then filled.
const Index = struct {
    e: *const Emitter,
    quests: []const block.Quest,
    calls: []const block.Call,
    /// By fact: the last walk of a stage that read it, so each stage is there once.
    seen: []u32,
    walk: u32 = 0,
    /// By fact: how many stages read it, or where in `out` the next is written.
    at: []u32,
    out: ?[]block.StageRef = null,
    ref: block.StageRef = .{ .quest = 0, .stage = 0 },

    // Each fact the stage's condition reads: those it names, and those the builtins and the changes it asks after read.
    fn stage(x: *Index, st: block.Stage) void {
        x.walk += 1;
        const b = x.e.c.b;
        for (b.terms.items[st.when.start..][0..st.when.len]) |word| {
            const t: Term = @bitCast(word);
            switch (t.op) {
                .fact, .keyed, .role, .happened => x.add(@intCast(t.arg)), // safe: a fact id is a u16
                .since_changed => {
                    const change = b.changes.items[t.arg];
                    x.add(change.fact);
                    x.add(change.clock);
                },
                .builtin => switch (x.calls[t.arg]) {
                    .none => {},
                    .since => |s| {
                        x.add(x.quests[s.quest].stages[s.stage].fact);
                        x.add(s.record);
                        x.add(s.fact);
                    },
                    .before => |s| {
                        x.add(x.quests[s.quest].stages[s.a].fact);
                        x.add(x.quests[s.quest].stages[s.b].fact);
                        x.add(s.latch);
                    },
                    .reached => |s| x.add(x.quests[s.quest].stages[s.stage].fact),
                },
                else => {},
            }
        }
    }

    fn add(x: *Index, fact: u16) void {
        if (x.seen[fact] == x.walk) return;
        x.seen[fact] = x.walk;
        if (x.out) |o| o[x.at[fact]] = x.ref;
        x.at[fact] += 1;
    }
};
