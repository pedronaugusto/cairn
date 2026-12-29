//! A story's quests, run over riverrun's facts: each instance's stages
//! reached as their conditions come to hold, its endings, the active set and
//! the journal. Every condition is watched by riverrun's `Watch` for the
//! instance it is for, with its roles, so a step evaluates only what read
//! what changed; a stage reached stops being watched, unless it is live, and
//! an instance that ends stops costing anything.
//!
//! Everything cairn keeps is the story's facts: each stage reached, each
//! instance's status, current stage and roles, what `since` and `before`
//! record. So a save of the facts is a save of the quests; on a restore,
//! `restored` builds the rest again from them, and a stage whose condition
//! holds (one a patch added, or fixed) is reached at the first step. The
//! active set and the journal are derived from the facts, never kept apart.
//!
//! cairn writes its own facts at once, as riverrun writes visits; what a stage
//! does (its effects) is emitted, never applied, and seen at the next step.
//! What an instance does in a round is worked out whole before any of it is
//! written, so an error leaves that instance where it was, to be tried again.
//! What stages do is worked out one effect after another, each over what
//! those said before it in the step will leave, as the host applies them.

const std = @import("std");
const expect = @import("shakedown").expect;
const aegis = @import("aegis");
const riverrun = @import("riverrun");
const block = @import("block.zig");
const load_ = @import("load.zig");
const Active = @import("Active.zig");
const why_ = @import("why.zig");

const Quests = @This();
const facts = riverrun.facts;
const story_ = riverrun.story;
const run = riverrun.run;
const react = riverrun.react;
const Value = facts.Value;
const Kind = block.Kind;

const ids = @import("ids.zig");
pub const QuestId = ids.QuestId;
pub const StageId = ids.StageId;
pub const Instance = ids.Instance;

/// Where an instance of a quest has got: not started, under way, ended, at an
/// ending that is a success or at one that is a failure, or given up before any.
pub const Status = enum { idle, active, done, failed, given_up };

/// The most rounds a step takes to a fixed point: cairn's own writes waking further stages.
pub const max_rounds = 64;
/// The most instances run at once.
pub const max_runs = 1 << 24;

/// What loading a story's quests, starting one and stepping them can fail with.
pub const Error = react.Watch.Error || load_.Error || error{
    /// The host is not bound to the story, or has not resolved the things it names.
    HostNotBound,
    /// `start` or `bind` for a quest that has started, but for `start` of one given up, which takes it again.
    AlreadyStarted,
    /// `giveUp` for an instance that has not started, or is over.
    NotUnderWay,
    /// Roles not of the quest's kinds, or not as many as it has.
    WrongRoles,
    /// A quest's instance reached two endings in one step: their conditions can hold at once.
    TwoEndings,
    /// A step went `max_rounds` rounds and stages still changed: live stages keep changing each other.
    NoFixedPoint,
    /// More than `max_runs` instances at once.
    TooManyInstances,
    /// `bind` for a quest that never starts itself: a `[start host]` or a repeat quest, whose roles `start` gives.
    HostStarts,
    /// The facts hold a repeat quest's count of instances below 0, or past the `facts.max_keys` a fact is kept for.
    WrongCount,
};

/// How much work one step may do.
pub const Options = struct {
    /// The most conditions one step evaluates, at least one; null for all that may have changed. Nothing is reached
    /// until every condition that may have changed is evaluated, over as many steps as that takes, so a budget
    /// changes when a stage is reached, never what is. One smaller than what changes at every step never gets
    /// there.
    budget: ?u32 = null,
};

/// What happened to an instance in a step.
pub const Event = struct {
    instance: Instance,
    what: What,

    pub const What = union(enum) {
        started,
        /// A stage reached, and what reaching it does: its effects, emitted for the host to apply, and where each is
        /// written, its place among the story's effects (`story.At.effect`), for an error applying it to be placed.
        reached: struct { stage: StageId, effects: []const facts.Effect, written: []const u32 = &.{} },
        /// A live stage whose condition no longer holds.
        left: StageId,
        /// The instance ended, at an outcome or a failure.
        ended: struct { stage: StageId, failed: bool },
        /// The instance was given up, by `giveUp`: what that does was said before it, as a stage reached, where the
        /// quest says any.
        given_up,
        /// A key of the active set, added or taken away.
        activated: Active.Key,
        deactivated: Active.Key,
    };
};

/// Why a stage is not reached, by `why`.
pub const Why = union(enum) {
    /// It is.
    reached,
    /// The instance has not started, and waits for this.
    not_started: enum {
        /// The host's `start`: the quest is one only the host starts.
        host,
        /// Its roles, by the host's `bind`.
        roles,
        /// A first stage of the quest, which this is not.
        first_stage,
    },
    /// The instance is over, done, failed or given up, without it.
    over: Status,
    /// The host's `giveUp`: no condition reaches it.
    giving_up,
    /// The next step: its condition holds now.
    next_step,
    /// What its condition waits for: a tree, each need followed by those one deeper that it holds.
    waits: []const why_.Need,
};

/// What a step did, or a `giveUp`, valid until the next of either.
pub const Step = struct { events: []const Event };

/// A journal line as it is said: its words, and what the game is told about some of them (`[wave]these[/wave]`), each
/// mark by the bytes of the words it is on.
pub const Said = struct { words: []const u8, marks: []const run.Mark = &.{} };

/// A journal entry: a stage reached, or an objective open.
pub const Entry = struct { stage: StageId, kind: Kind, open: bool };

// One instance being run: what is watched for it.
const Run = struct {
    quest: u32,
    key: u64,
    status: Status,
    /// By stage: its condition, while it is watched.
    watched: []Watched,
    /// The moments its conditions saw when it could not move, for when it can: they are over in the facts by then.
    moments: []const Moment = &.{},
};

// What a `(moment)` held while conditions saw it.
const Moment = struct { fact: facts.FactId, value: Value };

// A stage's condition: its place in the watch while it is watched, and what it held when it was last evaluated, until
// the run has done what that asks.
const Watched = struct {
    cond: ?react.CondId = null,
    holds: ?bool = null,
    /// It held by a moment, and the run could not move: the moment is over, and the stage is reached once the run can.
    owed: bool = false,
};

gpa: std.mem.Allocator,
story: *const story_.Story,
store: facts.Store,
host: *const run.Host,
owners: *const [facts.max_scopes]u64,
options: Options,
/// Holds the plan, read from the story.
arena: *std.heap.ArenaAllocator,
loaded: load_.Loaded,
/// On `arena`, so a builtin's answer finds it however `Quests` moves.
answers: *Answers,
/// The facts as cairn reads them, and where it writes its own: the watch's view of the host's store (a moment the
/// quests have seen is over there, though the store holds it on for the story's rules) and that store, or while what a
/// run does is worked out, `seen` and `kept`.
now: facts.Store,
to: facts.Store,
/// What a run's move writes, handed to the host's store once none of it can fail.
kept: facts.Ahead,
/// Over `kept`: the moments the run's conditions saw, which its effects read though the facts hold them no longer.
seen: facts.Ahead,
/// Over `seen`: what the effects said this step will leave. Null where they are still to be gone through.
emitted: ?facts.Ahead = null,
/// The moments the conditions of this round saw.
happened: std.ArrayList(Moment) = .empty,
watch: react.Watch,
/// A quest that runs once is run `quest`; a repeat quest's instances follow.
runs: std.ArrayList(Run) = .empty,
free: std.ArrayList(u32) = .empty,
active: Active = .{},
/// Events the host's own `start` made, said at the next step, or by the next `giveUp`.
queued: std.ArrayList(Event) = .empty,
events: std.ArrayList(Event) = .empty,
/// The last step returned an error: `events` are what it did, which the next says.
failed: bool = false,
/// What a step's reached stages do, valid until the next step.
step_arena: std.heap.ArenaAllocator,
/// What `kept` and `seen` hold, until the next run's.
move_arena: std.heap.ArenaAllocator,
/// What `say` writes, valid until the next.
say_arena: std.heap.ArenaAllocator,
/// What a stage is watched for, until its watch has its own.
watch_arena: std.heap.ArenaAllocator,
/// The stages whose conditions were evaluated and not yet acted on, as their watch knows them: the run and the stage.
held: std.ArrayList(u32) = .empty,
pending: std.ArrayList(Change) = .empty,
/// How many conditions the steps have evaluated, in all: what a host measures a budget by.
evaluations: u64 = 0,
/// What of the story the named error the last step or `say` returned was met at, where cairn knows more than its
/// watch: an effect of a stage, a journal line's value.
met: ?story_.At = null,

const Change = struct { run: u32, stage: u8, reach: bool };

// How a run is over: at an ending it reached, or given up.
const Ending = union(enum) { stage: u8, given_up };

// An error a step met, and what of the story it was met at.
const Met = struct { err: Error, at: ?story_.At = null };

// What a stage's condition is watched as: its run and its place in the quest.
fn userOf(r: u32, k: u8) u32 {
    return (r << 8) | k;
}

/// The quests of `s` over `store`, as its facts hold them: a new game's, or a save's. The story, store, host and
/// owners outlive it. A `(moment)` waits for the quests as it does for the story's rules, in whichever order the host
/// steps them, so they are stepped as the facts change, or let go with `deinit`.
pub fn init(gpa: std.mem.Allocator, s: *const story_.Story, store: facts.Store, host: *const run.Host, owners: *const [facts.max_scopes]u64, options: Options) Error!Quests {
    if (!host.serves(s)) return error.HostNotBound;
    const arena = try gpa.create(std.heap.ArenaAllocator);
    arena.* = .init(gpa);
    errdefer {
        arena.deinit();
        gpa.destroy(arena);
    }
    const loaded = try load_.load(arena.allocator(), s);
    const answers = try arena.allocator().create(Answers);
    var q: Quests = .{
        .gpa = gpa,
        .story = s,
        .store = store,
        .host = host,
        .owners = owners,
        .options = options,
        .arena = arena,
        .loaded = loaded,
        .answers = answers,
        .now = store,
        .to = store,
        .kept = undefined,
        .seen = undefined,
        .watch = undefined,
        .step_arena = .init(gpa),
        .move_arena = .init(gpa),
        .say_arena = .init(gpa),
        .watch_arena = .init(gpa),
    };
    answers.* = .{ .loaded = &q.loaded, .store = store, .story = s };
    errdefer q.watch_arena.deinit();
    q.watch = try .init(gpa, s, store, host, owners, .{ .builtins = q.builtins() });
    errdefer q.deinitRuns();
    q.finish();
    try q.rebuild();
    // the plan moves with `q`: what answers the builtins holds its own copy
    const kept = try arena.allocator().create(load_.Loaded);
    kept.* = q.loaded;
    answers.loaded = kept;
    return q;
}

pub fn deinit(q: *Quests) void {
    q.deinitRuns();
    q.arena.deinit();
    q.gpa.destroy(q.arena);
    q.step_arena.deinit();
    q.move_arena.deinit();
    q.say_arena.deinit();
    q.watch_arena.deinit();
    q.* = undefined;
}

fn deinitRuns(q: *Quests) void {
    const gpa = q.gpa;
    for (q.runs.items, 0..) |r, i| {
        q.forget(@intCast(i)); // safe: at most max_runs
        gpa.free(r.watched);
    }
    q.runs.deinit(gpa);
    q.happened.deinit(gpa);
    q.free.deinit(gpa);
    q.active.deinit(gpa);
    q.queued.deinit(gpa);
    q.events.deinit(gpa);
    q.held.deinit(gpa);
    q.pending.deinit(gpa);
    q.watch.deinit();
}

/// What a builtin's answer reads: the plan, the facts and the story, where they stay while the quests move.
pub const Answers = struct { loaded: *const load_.Loaded, store: facts.Store, story: *const story_.Story };

/// What answers cairn's builtins (`since`, `before`) in the story's own conditions and words, for a session that
/// tells a story whose scenes read them.
pub fn builtins(q: *const Quests) run.Builtins {
    return .{ .user = q.answers, .call = answer };
}

/// After the host restored the facts (a save loaded, a moment gone back to): everything cairn keeps beside the
/// facts is built again from them. Nothing is said of it: the active set is what `active` gives now. A `(moment)` still
/// on, which the story's rules have yet to see, is seen at the next step, though the quests had seen it before.
pub fn restored(q: *Quests) Error!void {
    const watch: react.Watch = try .init(q.gpa, q.story, q.store, q.host, q.owners, .{ .builtins = q.builtins() });
    q.deinitRuns();
    q.watch = watch;
    q.runs = .empty;
    q.free = .empty;
    q.active = .{};
    q.queued = .empty;
    q.events = .empty;
    q.failed = false;
    q.held = .empty;
    q.pending = .empty;
    q.happened = .empty;
    q.finish();
    try q.rebuild();
}

// ---------------------------------------------------------------- the story's quests

pub fn quests(q: *const Quests) []const block.Quest {
    return q.loaded.plan.quests;
}

fn plan(q: *const Quests, quest: QuestId) block.Quest {
    return q.loaded.plan.quests[quest.raw()];
}

/// A quest by its qualified name, `module.name`.
pub fn questNamed(q: *const Quests, name: []const u8) ?QuestId {
    for (q.loaded.plan.quests, 0..) |p, i| if (std.mem.eql(u8, q.story.section(.fromRaw(p.section)).name, name)) return .fromRaw(@intCast(i)); // safe: at most max_quests
    return null;
}

/// A stage of `quest` by its name in the quest.
pub fn stageNamed(q: *const Quests, quest: QuestId, name: []const u8) ?StageId {
    for (q.plan(quest).stages, 0..) |st, k| {
        const full = q.story.section(.fromRaw(st.section)).name;
        const dot = std.mem.findScalarLast(u8, full, '.') orelse continue;
        if (std.mem.eql(u8, full[dot + 1 ..], name)) return .fromRaw(@intCast(k)); // safe: at most max_stages
    }
    return null;
}

/// The stages that read `fact` in their conditions, or through a builtin they call there: the story's dependency
/// index, for tools.
pub fn readers(q: *const Quests, fact: facts.FactId) []const block.StageRef {
    return q.loaded.plan.readers.of(fact.raw());
}

/// The quests that start themselves and are given roles: the host binds them (`bind`) before they can.
pub fn unbound(q: *const Quests, out: []QuestId) []QuestId {
    var n: usize = 0;
    for (q.loaded.plan.quests, 0..) |p, i| {
        if (!p.starts_itself or p.roles.len == 0 or n == out.len) continue;
        if (q.runs.items[i].status == .idle and !q.bound(@intCast(i))) { // safe: at most max_quests
            out[n] = .fromRaw(@intCast(i)); // safe: at most max_quests
            n += 1;
        }
    }
    return out[0..n];
}

// ---------------------------------------------------------------- reading an instance

fn readFact(q: *const Quests, raw: u16, key: u64) Value {
    return readIn(q.story, q.now, raw, key);
}

// A fact, for the instance `key` where it is kept per one.
fn readIn(s: *const story_.Story, store: facts.Store, raw: u16, key: u64) Value {
    const f: facts.FactId = .fromRaw(raw);
    if (s.fact(f).key == .none) return store.get(f);
    if (key == Value.no_ref) return s.fact(f).start();
    return store.getKey(f, key);
}

fn writeFact(q: *Quests, raw: u16, key: u64, v: Value) Error!void {
    const f: facts.FactId = .fromRaw(raw);
    if (q.story.fact(f).key == .none) return q.to.set(f, v);
    return q.to.setKey(f, key, v);
}

// From here what cairn writes is kept ahead of the host's facts, and read there, until `kept.commit` hands it down
// or `finish` forgets it.
fn begin(q: *Quests) void {
    _ = q.move_arena.reset(.retain_capacity);
    q.kept = .init(q.watch.view(), q.move_arena.allocator());
    q.seen = .init(q.kept.store(), q.move_arena.allocator());
    q.to = q.kept.store();
    q.now = q.seen.store();
    q.answers.store = q.now;
}

fn finish(q: *Quests) void {
    q.to = q.store;
    q.now = q.watch.view();
    q.answers.store = q.now;
}

// ---------------------------------------------------------------- the moments

// Takes what the story's moments hold now, which every condition that reads one has seen: a moment seen before, and
// held on in the store for another watch, is over here, and is not taken again.
fn takeMoments(q: *Quests) Error!void {
    q.happened.clearRetainingCapacity();
    for (q.loaded.happenings) |f| {
        const v = q.now.get(f);
        if (v.eql(q.story.fact(f).start())) continue;
        try q.happened.append(q.gpa, .{ .fact = f, .value = try run.eval.own(q.step_arena.allocator(), v) });
    }
}

// The run about to move reads the moments its conditions saw: this round's, and those kept since it could not move.
fn seeMoments(q: *Quests, r: u32) Error!void {
    const s = q.seen.store();
    for (q.runs.items[r].moments) |m| try s.set(m.fact, m.value);
    for (q.happened.items) |m| try s.set(m.fact, m.value);
}

// Keeps for the run, which could not move, the moments its conditions saw: of one it kept already, the last.
fn keepMoments(q: *Quests, r: u32) error{OutOfMemory}!void {
    if (q.happened.items.len == 0) return;
    const old = q.runs.items[r].moments;
    var kept: std.ArrayList(Moment) = try .initCapacity(q.gpa, old.len + q.happened.items.len);
    errdefer {
        for (kept.items) |m| freeMoment(q.gpa, m);
        kept.deinit(q.gpa);
    }
    for (q.happened.items) |m| kept.appendAssumeCapacity(.{ .fact = m.fact, .value = try run.eval.own(q.gpa, m.value) });
    for (old) |m| {
        const again = for (q.happened.items) |h| {
            if (h.fact.eql(m.fact)) break true;
        } else false;
        if (!again) kept.appendAssumeCapacity(.{ .fact = m.fact, .value = try run.eval.own(q.gpa, m.value) });
    }
    const list = try kept.toOwnedSlice(q.gpa);
    q.forget(r);
    q.runs.items[r].moments = list;
}

fn forget(q: *Quests, r: u32) void {
    const x = &q.runs.items[r];
    for (x.moments) |m| freeMoment(q.gpa, m);
    q.gpa.free(x.moments);
    x.moments = &.{};
}

fn freeMoment(gpa: std.mem.Allocator, m: Moment) void {
    if (m.value == .text) gpa.free(m.value.text);
}

/// Where an instance has got: idle until it starts, given its roles by `bind` or not, then active until it ends.
pub fn status(q: *const Quests, i: Instance) Status {
    const v = q.readFact(q.plan(i.quest).status, i.key).one_of;
    return std.enums.fromInt(Status, v) orelse .idle;
}

// A status as `@status` holds it: its place among `written.statuses`, which lists them in `Status`'s order.
fn statusValue(s: Status) Value {
    return .{ .one_of = @backingInt(s) };
}

// What `@status` holds, past `Status`, for a quest that `bind` gave its roles and that has not started.
const bound_status: Value = .{ .one_of = @typeInfo(Status).@"enum".field_names.len };

/// Whether the instance has reached the stage.
pub fn reached(q: *const Quests, i: Instance, stage: StageId) bool {
    return q.readFact(q.plan(i.quest).stages[stage.raw()].fact, i.key).boolean;
}

/// The stage the instance reached last, while it is reached. `@current` always holds a stage, the first before any
/// is reached: it names the current one only while that stage is reached.
pub fn current(q: *const Quests, i: Instance) ?StageId {
    const p = q.plan(i.quest);
    if (p.current == block.none16) return null;
    const v = q.readFact(p.current, i.key).one_of;
    if (v >= p.stages.len) return null;
    const stage: StageId = .fromRaw(@intCast(v)); // safe: below max_stages
    return if (q.reached(i, stage)) stage else null;
}

/// The value the instance was given for its quest's role `role`.
pub fn role(q: *const Quests, i: Instance, which: usize) Value {
    return q.readFact(q.plan(i.quest).roles[which], i.key);
}

/// How many instances a repeat quest has started: its instances are keyed 1 to this.
pub fn started(q: *const Quests, quest: QuestId) u64 {
    const p = q.plan(quest);
    if (!p.repeat) return @intFromBool(q.status(.{ .quest = quest }) != .idle);
    return @intCast(@max(0, q.store.get(.fromRaw(p.count)).int)); // safe: a count is never negative
}

// How many instances a repeat quest has started, where its facts hold a count it can have come to.
fn counted(q: *const Quests, p: block.Quest) error{WrongCount}!u64 {
    const n = q.store.get(.fromRaw(p.count)).int;
    if (n < 0 or n > facts.max_keys) return error.WrongCount;
    return @intCast(n); // safe: checked above
}

/// The active set: every key an active instance keeps active now, valid until the next step.
pub fn activeSet(q: *const Quests) []const Active.Entry {
    return q.active.list.items;
}

// ---------------------------------------------------------------- starting

/// Starts a quest with its roles, in the order its `(role)` facts are written: a repeat quest's new instance,
/// keyed by the next of its count, or the one run of a quest that runs once. Its stages are evaluated at the next
/// step, which says it started. A repeat quest starts `facts.max_keys` instances, and is refused another:
/// `error.TooManyKeys`. A role's value its fact cannot hold is refused by the store's own error, and nothing is written.
/// A quest that runs once and was given up is taken again by it: its own facts, its stages among them, go back to where
/// they start, but for its clocks and those kept per thing, and the story's stay as they are, so a stage they still
/// hold for is reached again, and does what it does again. After `OutOfMemory`, `restored` builds again what is kept
/// beside the facts, and `status` says whether the instance was made: it is under way, or nothing of it is there.
pub fn start(q: *Quests, quest: QuestId, roles: []const Value) Error!Instance {
    const p = q.plan(quest);
    try q.fits(p, roles);
    const before = q.status(.{ .quest = quest });
    if (!p.repeat and before != .idle and before != .given_up) return error.AlreadyStarted;
    const key = if (p.repeat) (try q.counted(p)) + 1 else Value.no_ref;
    if (p.repeat and key > facts.max_keys) return error.TooManyKeys;
    try q.queued.ensureUnusedCapacity(q.gpa, 1);
    const r = if (p.repeat) try q.newRun(quest.raw(), key) else quest.raw();
    {
        // nothing is watched for a new run yet, so letting it go cannot fail
        errdefer q.release(r);
        q.begin();
        defer q.finish();
        if (p.repeat) try q.writeFact(p.count, key, .{ .int = @intCast(key) }); // safe: at most max_keys
        if (before == .given_up) for (p.fresh) |f| try q.writeFact(f, key, q.story.fact(.fromRaw(f)).start());
        for (p.roles, roles) |f, v| try q.writeFact(f, key, v);
        try q.writeFact(p.status, key, statusValue(.active));
        try q.kept.commit();
    }
    // from here the instance is under way in the facts, and its run stays whatever fails: `restored` finds it there
    // only now, for the watch borrows a role's text from the host's facts
    // the first stages of a quest bound before it started were watched for the roles it had then
    try q.unwatch(r);
    try q.watchAll(r);
    q.runs.items[r].status = .active;
    const i: Instance = .{ .quest = quest, .key = key };
    q.queued.appendAssumeCapacity(.{ .instance = i, .what = .started });
    return i;
}

/// Gives a quest that starts itself its roles, after which it starts when one of its first stages is reached. Values
/// are refused, and `OutOfMemory` is met, as by `start`. A quest only the host starts is given its roles by `start`,
/// and is refused here: `error.HostStarts`.
pub fn bind(q: *Quests, quest: QuestId, roles: []const Value) Error!void {
    const p = q.plan(quest);
    if (p.repeat or !p.starts_itself) return error.HostStarts;
    try q.fits(p, roles);
    if (q.status(.{ .quest = quest }) != .idle) return error.AlreadyStarted;
    {
        q.begin();
        defer q.finish();
        for (p.roles, roles) |f, v| try q.writeFact(f, Value.no_ref, v);
        try q.writeFact(p.status, Value.no_ref, bound_status);
        try q.kept.commit();
    }
    try q.unwatch(quest.raw());
    try q.watchStarts(quest.raw());
}

/// Gives up an instance under way, at once: the player's or the game's word, never the story's. It is over: its keys
/// leave the active set, nothing reaches a stage of it from then on, and its journal stays to be read. What giving it up does
/// is the quest's to say, in the part it marks `[given_up]`: that is reached, its effects among the events returned,
/// for the host to apply before it saves, as a step's; a quest with none is given up with nothing said but that.
/// Nothing the quest did before is undone, for cairn cannot know what became of it. What earlier calls and a step that
/// failed had still to say is said first. An instance that has not started, or is over, is `error.NotUnderWay`. A quest
/// that runs once is taken again by `start`; of a repeat quest `start` makes another. Where it fails the instance is as
/// it was, and what was still to be said is said by the next step; after `OutOfMemory`, `restored` builds again what is
/// kept beside the facts.
pub fn giveUp(q: *Quests, i: Instance) Error!Step {
    const r = q.runOf(i) orelse return error.NotUnderWay;
    errdefer q.failed = true;
    try q.unsaid();
    try q.carry(r, &.{}, .given_up);
    q.failed = false;
    q.met = null;
    return .{ .events = q.events.items };
}

/// Why the instance has not reached the stage: what its condition still waits for, each part as the story writes it with
/// what its sides hold now (`asked >= 3`, 1 and 3), or what comes before that. It is worked out from the facts as they
/// are, by the evaluation a step makes, and changes nothing: for a journal that shows how far, `7 of 10`, and for tools.
/// Of a quest that starts itself and has not, its first stages are told as if it had, for they are what starts it. What
/// is returned is in `a`. A condition that cannot be evaluated is its named error, met at `metAt`.
pub fn why(q: *Quests, a: std.mem.Allocator, i: Instance, stage: StageId) Error!Why {
    const p = q.plan(i.quest);
    const st = p.stages[stage.raw()];
    if (q.reached(i, stage)) return .reached;
    switch (q.status(i)) {
        .idle => {
            if (!p.starts_itself) return .{ .not_started = .host };
            if (p.roles.len > 0 and !q.bound(i.quest.raw())) return .{ .not_started = .roles };
            if (!opens(st)) return .{ .not_started = .first_stage };
        },
        .active => if (st.kind == .given_up) return .giving_up,
        .done, .failed, .given_up => |s| return .{ .over = s },
    }
    q.met = null;
    const names: why_.Names = .{ .plan = q.loaded.plan, .quest = i.quest.raw() };
    const needs = try why_.needs(a, try q.context(a, i, st), names, .{ .start = st.when.start, .len = st.when.len });
    return if (needs) |n| .{ .waits = n } else .next_step;
}

// The run of an instance under way.
fn runOf(q: *const Quests, i: Instance) ?u32 {
    if (q.status(i) != .active) return null;
    const quest = i.quest.raw();
    if (!q.plan(i.quest).repeat) return quest;
    // the instances of the repeat quests follow the quests
    for (q.runs.items[q.loaded.plan.quests.len..], q.loaded.plan.quests.len..) |x, r| {
        if (x.status == .active and i.quest.eql(.fromRaw(x.quest)) and x.key == i.key) return @intCast(r); // safe: at most max_runs
    }
    return null;
}

// Whether the quest's role facts can hold `roles`: what the store would refuse is refused before anything is written.
fn fits(q: *const Quests, p: block.Quest, roles: []const Value) Error!void {
    if (roles.len != p.roles.len) return error.WrongRoles;
    for (p.roles, roles) |f, v| {
        const d = q.story.fact(.fromRaw(f));
        if (@as(facts.Kind, v) != d.kind) return error.WrongRoles;
        switch (v) {
            .one_of => |x| if (x >= q.story.items(d.enumeration.?).len) return error.ItemOutOfRange, // a `one of` has its values
            .set_of => |x| if (x.findLastSet()) |last| {
                if (last >= q.story.items(d.enumeration.?).len) return error.ItemOutOfRange; // a set has its items
            },
            .text => |x| {
                if (x.len > facts.max_text) return error.TextTooLong;
                if (!std.unicode.utf8ValidateSlice(x)) return error.NotUtf8;
            },
            .int => |x| if (d.bounds) |b| if (!b.holds(x)) return error.OutOfBounds,
            .boolean, .ref => {},
        }
    }
}

// Whether a quest that runs once, and has not started, was given its roles.
fn bound(q: *const Quests, quest: u32) bool {
    return q.store.get(.fromRaw(q.loaded.plan.quests[quest].status)).eql(bound_status);
}

fn newRun(q: *Quests, quest: u32, key: u64) Error!u32 {
    // letting it go must not fail
    try q.free.ensureUnusedCapacity(q.gpa, 1);
    const stages = q.loaded.plan.quests[quest].stages.len;
    const watched = try q.gpa.alloc(Watched, stages);
    errdefer q.gpa.free(watched);
    @memset(watched, .{});
    const r: Run = .{ .quest = quest, .key = key, .status = .idle, .watched = watched };
    const at: u32 = if (q.free.pop()) |f| f else blk: {
        if (q.runs.items.len == max_runs) return error.TooManyInstances;
        try q.runs.append(q.gpa, undefined);
        break :blk @intCast(q.runs.items.len - 1); // safe: below max_runs
    };
    q.runs.items[at] = r;
    return at;
}

// ---------------------------------------------------------------- watching

fn instanceOf(q: *const Quests, r: u32) Instance {
    const x = q.runs.items[r];
    return .{ .quest = .fromRaw(x.quest), .key = x.key };
}

// The roles a stage's terms read, as the instance was given them (its facts keep them): the quest's own, or a shared
// stage's read as the quest's.
fn rolesFor(q: *const Quests, a: std.mem.Allocator, i: Instance, st: block.Stage) error{OutOfMemory}![]const run.Role {
    const out = try a.alloc(run.Role, st.roles.len);
    for (out, st.roles) |*o, x| o.* = .{ .fact = .fromRaw(x.fact), .value = q.role(i, x.role) };
    return out;
}

fn watchStage(q: *Quests, r: u32, k: u8) Error!void {
    const x = q.runs.items[r];
    if (x.watched[k].cond != null) return;
    const st = q.loaded.plan.quests[x.quest].stages[k];
    _ = q.watch_arena.reset(.retain_capacity);
    const a = q.watch_arena.allocator();
    const roles = try q.rolesFor(a, q.instanceOf(r), st);
    const also = q.loaded.also[x.quest][k];
    const reads = try a.alloc(react.Read, also.len);
    for (reads, also) |*o, y| o.* = .{ .fact = y.fact, .key = if (y.own and x.key != Value.no_ref) x.key else null };
    const when: story_.Range = .{ .start = st.when.start, .len = st.when.len };
    x.watched[k] = .{ .cond = try q.watch.add(when, userOf(r, k), .{ .this = x.key, .roles = roles, .also = reads }) };
}

// Every stage of an active run that can still change: those not reached, and the live.
fn watchAll(q: *Quests, r: u32) Error!void {
    const x = q.runs.items[r];
    const p = q.loaded.plan.quests[x.quest];
    const i = q.instanceOf(r);
    for (p.stages, 0..) |st, k| {
        if (st.kind == .given_up) continue; // `giveUp` reaches it, never a condition
        if (st.live or !q.reached(i, .fromRaw(@intCast(k)))) try q.watchStage(r, @intCast(k)); // safe: at most max_stages
    }
}

// The stages a quest that starts itself starts at: those with no `after`.
fn watchStarts(q: *Quests, r: u32) Error!void {
    const p = q.loaded.plan.quests[q.runs.items[r].quest];
    for (p.stages, 0..) |st, k| if (opens(st)) try q.watchStage(r, @intCast(k)); // safe: at most max_stages
}

// Whether a quest starts by this stage: a first stage of its own, for one it inherits from shared rules is reached once
// it has started.
fn opens(st: block.Stage) bool {
    return st.after.len == 0 and !st.inherited and st.kind != .given_up;
}

fn unwatchStage(q: *Quests, r: u32, k: u8) Error!void {
    const w = &q.runs.items[r].watched[k];
    try q.watch.remove(w.cond orelse return);
    w.* = .{};
}

fn unwatch(q: *Quests, r: u32) Error!void {
    for (0..q.runs.items[r].watched.len) |k| try q.unwatchStage(r, @intCast(k)); // safe: at most max_stages
}

// Everything kept beside the facts, built from them: each run, what is watched for it, and the active set.
fn rebuild(q: *Quests) Error!void {
    const ps = q.loaded.plan.quests;
    try q.runs.ensureTotalCapacity(q.gpa, ps.len);
    for (ps, 0..) |p, i| {
        const watched = try q.gpa.alloc(Watched, p.stages.len);
        @memset(watched, .{});
        q.runs.appendAssumeCapacity(.{ .quest = @intCast(i), .key = Value.no_ref, .status = .idle, .watched = watched }); // safe: at most max_quests
    }
    for (ps, 0..) |p, i| {
        const quest: QuestId = .fromRaw(@intCast(i)); // safe: at most max_quests
        if (!p.repeat) {
            try q.resumeRun(@intCast(i), .{ .quest = quest }); // safe: at most max_quests
            continue;
        }
        const n = try q.counted(p);
        var key: u64 = 1;
        while (key <= n) : (key += 1) {
            const at: Instance = .{ .quest = quest, .key = key };
            // one that ended is only its facts, which its journal still reads
            if (q.status(at) != .active) {
                try q.repair(at);
                continue;
            }
            const r = try q.newRun(@intCast(i), key); // safe: at most max_quests
            try q.resumeRun(r, at);
        }
    }
}

// A run as its facts left it: watched as its status says, and its keys in the active set.
fn resumeRun(q: *Quests, r: u32, i: Instance) Error!void {
    const s = q.status(i);
    q.runs.items[r].status = s;
    try q.repair(i);
    switch (s) {
        .active => {
            try q.watchAll(r);
            try q.activate(r, null);
        },
        .idle => if (q.plan(i.quest).starts_itself and (q.plan(i.quest).roles.len == 0 or q.bound(r))) try q.watchStarts(r),
        .done, .failed, .given_up => {},
    }
}

// What a patch left a save without, for an instance that ended as for one active: its journal is read either way.
fn repair(q: *Quests, i: Instance) Error!void {
    try q.repairCurrent(i);
    try q.repairRecords(i);
}

// A save whose current stage a patch took away, or never had one: the last stage written that is reached.
fn repairCurrent(q: *Quests, i: Instance) Error!void {
    const p = q.plan(i.quest);
    if (p.current == block.none16 or q.current(i) != null) return;
    var k = p.stages.len;
    while (k > 0) {
        k -= 1;
        if (q.reached(i, .fromRaw(@intCast(k)))) return q.writeFact(p.current, i.key, .{ .one_of = @intCast(k) }); // safe: at most max_stages
    }
}

// A save that reached a stage before a patch counted from it holds no record of it: `since` counts from now, and
// `before(a, b)` holds where `b` was never reached. Of a live `b`, which may have been reached and left, and of two
// both reached, the save cannot say which came first, and `before` does not hold.
fn repairRecords(q: *Quests, i: Instance) Error!void {
    const stages = q.plan(i.quest).stages;
    for (q.loaded.calls[i.quest.raw()]) |ci| switch (q.loaded.plan.calls[ci]) {
        .none => {},
        .since => |x| if (q.reached(i, .fromRaw(x.stage)) and q.readFact(x.record, i.key).int == block.not_taken) {
            try q.writeFact(x.record, i.key, .{ .int = block.recordOf(q.readFact(x.fact, i.key).int) });
        },
        .before => |x| {
            if (stages[x.b].live or q.reached(i, .fromRaw(x.b)) or !q.reached(i, .fromRaw(x.a))) continue;
            if (!q.readFact(x.latch, i.key).boolean) try q.writeFact(x.latch, i.key, .{ .boolean = true });
        },
        .reached => {}, // it keeps no record, and is not among them
    };
}

// ---------------------------------------------------------------- the builtins

fn answer(user: ?*anyopaque, _: *const story_.Story, index: u32, cx: run.Context) error{BuiltinFailed}!Value {
    const a: *const Answers = @ptrCast(@alignCast(user)); // safe: made by `builtins` from an *Answers
    const plan_ = a.loaded.plan;
    if (index >= plan_.calls.len) return error.BuiltinFailed;
    switch (plan_.calls[index]) {
        .none => return error.BuiltinFailed,
        .since => |x| {
            const p = plan_.quests[x.quest];
            if (!readIn(a.story, a.store, p.stages[x.stage].fact, cx.this).boolean) return .{ .int = 0 };
            const record = readIn(a.story, a.store, x.record, cx.this).int;
            if (record == block.not_taken) return .{ .int = 0 };
            return .{ .int = readIn(a.story, a.store, x.fact, cx.this).int -| block.countsFrom(record) };
        },
        .before => |x| return .{ .boolean = readIn(a.story, a.store, x.latch, cx.this).boolean },
        .reached => |x| return .{ .int = @intFromBool(readIn(a.story, a.store, plan_.quests[x.quest].stages[x.stage].fact, cx.this).boolean) },
    }
}

// ---------------------------------------------------------------- a step

/// Evaluates what may have changed since the last step, reaching stages to a fixed point, and says what happened.
/// One that fails loses nothing: an instance whose move failed is where it was, to be tried again at the next step,
/// the others have moved, and the next step says what they did. Where that one fails too, it says what both did, and
/// the one after it returns the error. A stage a `(moment)` brought on is still reached once its instance can move,
/// though the moment is over, and its effects read what the moment held; an ending a moment brought beside another is
/// over with it. After `OutOfMemory`, `restored` builds again what is kept beside the facts.
pub fn step(q: *Quests) Error!Step {
    try q.unsaid();
    var left: ?u32 = if (q.options.budget) |b| @max(1, b) else null;
    var failed: ?Met = null;
    var rounds: u32 = 0;
    while (true) : (rounds += 1) {
        if (rounds == max_rounds) return q.fail(.{ .err = error.NoFixedPoint });
        const all = q.evaluate(&left) catch |e| return q.fail(.{ .err = e, .at = q.watch.met });
        // the budget spent before every condition was seen: what the seen ones hold waits for the rest
        if (!all) break;
        const moved = q.round(&failed) catch |e| return q.fail(.{ .err = e });
        if (!moved) break;
        // the budget spent to the last: what the move changed is evaluated in the next step
        if (left == 0) break;
    }
    if (failed) |f| return q.fail(f);
    q.failed = false;
    q.met = null;
    return .{ .events = q.events.items };
}

// Begins what a step or a `giveUp` says: what a step that failed did first, then what the host's calls since made.
fn unsaid(q: *Quests) error{OutOfMemory}!void {
    q.met = null;
    if (!q.failed) q.events.clearRetainingCapacity();
    // the moments the last step's conditions saw are over, and held where what it said is
    q.happened.clearRetainingCapacity();
    // the effects of a stage reached in a step that failed are still to be said
    if (q.events.items.len == 0) _ = q.step_arena.reset(.retain_capacity);
    try q.events.appendSlice(q.gpa, q.queued.items);
    q.queued.clearRetainingCapacity();
    // the host's facts may have changed since the last: what the effects still to be said leave is worked out anew
    q.emitted = null;
}

// A step that failed: its error, what it did kept for the next to say. Where the one before it failed too, what they
// did is said now: what failed is met again at the next step, which returns it.
fn fail(q: *Quests, f: Met) Error!Step {
    q.failed = !q.failed or q.events.items.len == 0;
    q.met = if (q.failed) f.at else null;
    return if (q.failed) f.err else .{ .events = q.events.items };
}

/// What of the story the named error the last `step`, `giveUp`, `why` or `say` returned was met at: a stage's condition,
/// one of its effects, or a value in a journal line; null where it is about nothing written (`TwoEndings`, `NoFixedPoint`).
pub fn metAt(q: *const Quests) ?story_.At {
    return q.met orelse q.watch.met;
}

/// The host's word that what a query reads changed: `family` is the stamp it declared, `keyed` the values of its
/// keyed parameters. The stages filed under it are evaluated at the next step.
pub fn bump(q: *Quests, family: []const u8, keyed: []const Value) Error!void {
    try q.watch.bump(family, keyed);
}

// Evaluates the conditions that may have changed, as many as the budget left (one at least) allows, and holds what
// each says. True once none is left: the moments they saw are then over for the quests, and `happened` has them.
// Where it fails, what it evaluated is evaluated again.
fn evaluate(q: *Quests, left: *?u32) Error!bool {
    q.watch.options.budget = left.*;
    const evaluated = try q.watch.evaluate();
    errdefer q.watch.again();
    try q.held.ensureUnusedCapacity(q.gpa, evaluated.len);
    const all = !q.watch.more();
    if (all) {
        try q.takeMoments();
        // before any run moves, so that a stage watched from then on is not brought on by what happened before
        try q.watch.finish();
    }
    q.evaluations += evaluated.len;
    if (left.*) |*l| l.* -= @intCast(evaluated.len); // safe: at most the budget
    for (evaluated) |e| {
        const w = &q.runs.items[e.user >> 8].watched[@as(u8, @truncate(e.user))]; // safe: the low byte is the stage
        if (w.holds == null) q.held.appendAssumeCapacity(e.user);
        w.holds = e.holds or w.owed;
    }
    return all;
}

// One round: what the conditions evaluated hold, applied run by run. False when nothing changed. A run that fails is
// where it was, and what its conditions hold stays held, for the next round or the next step to try again.
fn round(q: *Quests, failed: *?Met) error{OutOfMemory}!bool {
    failed.* = null;
    q.pending.clearRetainingCapacity();
    try q.pending.ensureUnusedCapacity(q.gpa, q.held.items.len);
    for (q.held.items) |user| {
        const r = user >> 8;
        const k: u8 = @truncate(user); // safe: the low byte is the stage
        const x = q.runs.items[r];
        // a run let go, or a stage no longer watched, since its condition was evaluated
        if (k >= x.watched.len) continue;
        const holds = x.watched[k].holds orelse continue;
        x.watched[k].holds = null;
        const st = q.loaded.plan.quests[x.quest].stages[k];
        const was = q.reached(q.instanceOf(r), .fromRaw(k));
        switch (x.status) {
            .idle => if (holds and st.after.len == 0) q.pending.appendAssumeCapacity(.{ .run = r, .stage = k, .reach = true }),
            .active => if (holds != was and (st.live or holds)) q.pending.appendAssumeCapacity(.{ .run = r, .stage = k, .reach = holds }),
            .done, .failed, .given_up => {},
        }
    }
    // a run that no longer has a move to make has none for the moments to be kept for
    for (q.held.items) |user| {
        const r = user >> 8;
        if (q.runs.items[r].moments.len == 0) continue;
        const moves = for (q.pending.items) |c| {
            if (c.run == r) break true;
        } else false;
        if (!moves) q.forget(r);
    }
    q.held.clearRetainingCapacity();
    if (q.pending.items.len == 0) return false;
    // the same order however the conditions were numbered: by run, then by stage
    std.mem.sort(Change, q.pending.items, {}, struct {
        fn less(_: void, a: Change, b: Change) bool {
            return a.run < b.run or (a.run == b.run and a.stage < b.stage);
        }
    }.less);
    var moved = false;
    var i: usize = 0;
    while (i < q.pending.items.len) {
        var j = i;
        while (j < q.pending.items.len and q.pending.items[j].run == q.pending.items[i].run) j += 1;
        const changes = q.pending.items[i..j];
        i = j;
        q.met = null;
        if (q.apply(changes[0].run, changes)) |_| {
            moved = true;
        } else |e| {
            if (failed.* == null) failed.* = .{ .err = e, .at = q.met };
            const quest = q.runs.items[changes[0].run].quest;
            const collided = e == error.TwoEndings;
            var keeps = !collided;
            for (changes) |c| {
                const w = &q.runs.items[c.run].watched[c.stage];
                w.holds = c.reach;
                // an ending a moment brought beside another is over with it: owed, the two would never come apart
                const over = collided and q.loaded.plan.quests[quest].stages[c.stage].kind.ends();
                if (c.reach and q.loaded.moments[quest][c.stage] and !over) {
                    w.owed = true;
                    keeps = true;
                }
                q.held.appendAssumeCapacity(userOf(c.run, c.stage)); // it was held before this round
            }
            if (keeps) try q.keepMoments(changes[0].run);
        }
    }
    return moved;
}

// What changed for one run this round, applied, and its ending where it reached one.
fn apply(q: *Quests, r: u32, changes: []const Change) Error!void {
    const p = q.loaded.plan.quests[q.runs.items[r].quest];
    var ending: ?Ending = null;
    for (changes) |c| if (c.reach and p.stages[c.stage].kind.ends()) {
        if (ending != null) return error.TwoEndings;
        ending = .{ .stage = c.stage };
    };
    try q.carry(r, changes, ending);
}

// A run's changes and its ending, carried out: its facts and what is said of it, then what is watched for it, then its
// keys.
fn carry(q: *Quests, r: u32, changes: []const Change, ending: ?Ending) Error!void {
    const p = q.loaded.plan.quests[q.runs.items[r].quest];
    const starts = q.runs.items[r].status == .idle;
    // a run that ends is let go, which must not fail once it has ended
    if (ending != null) try q.free.ensureUnusedCapacity(q.gpa, 1);
    var was: [block.max_keys]u32 = undefined;
    const before = q.keysOf(r, &was);
    try q.move(r, changes, starts, ending);
    q.runs.items[r].status = q.status(q.instanceOf(r));
    if (ending != null) {
        try q.unwatch(r);
    } else if (starts) {
        try q.unwatch(r);
        try q.watchAll(r);
    } else for (changes) |c| if (c.reach and !p.stages[c.stage].live) try q.unwatchStage(r, c.stage);
    q.forget(r);
    try q.activate(r, before);
    if (ending != null) q.release(r);
}

// The facts and the events of a run's changes: started if it was idle, its stages reached and left, then the latches
// of what it reached, then its ending. All of them, or none where one cannot be worked out.
fn move(q: *Quests, r: u32, changes: []const Change, starts: bool, ending: ?Ending) Error!void {
    const i = q.instanceOf(r);
    const said = q.events.items.len;
    errdefer {
        q.events.shrinkRetainingCapacity(said);
        q.emitted = null;
    }
    q.begin();
    defer q.finish();
    try q.seeMoments(r);
    if (starts) {
        try q.writeFact(q.plan(i.quest).status, i.key, statusValue(.active));
        try q.events.append(q.gpa, .{ .instance = i, .what = .started });
    }
    for (changes) |c| if (c.reach) try q.reach(r, c.stage) else try q.leave(r, c.stage);
    for (changes) |c| if (c.reach) try q.latch(r, c.stage);
    if (ending) |e| switch (e) {
        .stage => |k| try q.end(r, k),
        .given_up => try q.drop(r),
    };
    try q.kept.commit();
}

fn reach(q: *Quests, r: u32, k: u8) Error!void {
    const i = q.instanceOf(r);
    const p = q.plan(i.quest);
    const st = p.stages[k];
    try q.writeFact(st.fact, i.key, .{ .boolean = true });
    if (p.current != block.none16) try q.writeFact(p.current, i.key, .{ .one_of = k });
    // what `since` counts from this stage is its fact's value now
    for (q.loaded.calls[i.quest.raw()]) |ci| switch (q.loaded.plan.calls[ci]) {
        .since => |x| if (x.stage == k) try q.writeFact(x.record, i.key, .{ .int = block.recordOf(q.readFact(x.fact, i.key).int) }),
        else => {},
    };
    const done = try q.effectsOf(r, st);
    try q.events.append(q.gpa, .{ .instance = i, .what = .{ .reached = .{ .stage = .fromRaw(k), .effects = done.effects, .written = done.written } } });
}

fn leave(q: *Quests, r: u32, k: u8) Error!void {
    const i = q.instanceOf(r);
    const p = q.plan(i.quest);
    try q.writeFact(p.stages[k].fact, i.key, .{ .boolean = false });
    // its stage no longer reached, `@current` names no current stage until another reached one is written
    if (p.current != block.none16) try q.repairCurrent(i);
    try q.events.append(q.gpa, .{ .instance = i, .what = .{ .left = .fromRaw(k) } });
}

// `before(a, b)` holds once `a` was reached while `b` was not: reached in the same round, neither came first.
fn latch(q: *Quests, r: u32, k: u8) Error!void {
    const i = q.instanceOf(r);
    for (q.loaded.calls[i.quest.raw()]) |ci| switch (q.loaded.plan.calls[ci]) {
        .before => |x| if (x.a == k and !q.reached(i, .fromRaw(x.b))) try q.writeFact(x.latch, i.key, .{ .boolean = true }),
        else => {},
    };
}

fn end(q: *Quests, r: u32, k: u8) Error!void {
    const i = q.instanceOf(r);
    const p = q.plan(i.quest);
    const failed = p.stages[k].kind == .fails;
    try q.writeFact(p.status, i.key, statusValue(if (failed) .failed else .done));
    try q.events.append(q.gpa, .{ .instance = i, .what = .{ .ended = .{ .stage = .fromRaw(k), .failed = failed } } });
}

// The quest given up: the stage that says what that does, where it has one, and its status.
fn drop(q: *Quests, r: u32) Error!void {
    const i = q.instanceOf(r);
    const p = q.plan(i.quest);
    for (p.stages, 0..) |st, k| if (st.kind == .given_up) {
        try q.reach(r, @intCast(k)); // safe: at most max_stages
        try q.latch(r, @intCast(k)); // safe: at most max_stages
        break;
    };
    try q.writeFact(p.status, i.key, statusValue(.given_up));
    try q.events.append(q.gpa, .{ .instance = i, .what = .given_up });
}

// A run ended, or never started, is let go, with nothing watched for it: a repeat quest's instance is only its facts
// from now on.
fn release(q: *Quests, r: u32) void {
    const x = q.runs.items[r];
    if (!q.loaded.plan.quests[x.quest].repeat) return;
    q.gpa.free(x.watched);
    q.runs.items[r] = .{ .quest = x.quest, .key = Value.no_ref, .status = .idle, .watched = &.{} };
    q.free.appendAssumeCapacity(r); // `carry` or `newRun` made room
}

// The facts as the effects said so far in this step will leave them, over those the run being moved reads. The host
// is given them all together and applies them in order.
fn emittedOver(q: *Quests) error{OutOfMemory}!*facts.Ahead {
    if (q.emitted == null) {
        q.emitted = facts.Ahead.init(q.now, q.step_arena.allocator());
        errdefer q.emitted = null;
        for (q.events.items) |e| switch (e.what) {
            .reached => |x| for (x.effects) |f| try q.emitted.?.take(f),
            else => {},
        };
    }
    return &q.emitted.?;
}

// What reaching a stage does: the effects of its body and of its lines, in order, each worked out for the instance
// over what those before it leave, and where each is written.
fn effectsOf(q: *Quests, r: u32, st: block.Stage) Error!struct { effects: []const facts.Effect, written: []const u32 } {
    const a = q.step_arena.allocator();
    var out: std.ArrayList(facts.Effect) = .empty;
    var written: std.ArrayList(u32) = .empty;
    const cx = try q.context(a, q.instanceOf(r), st);
    const ahead = try q.emittedOver();
    // `since` and `before` read what the effects before them leave, as the facts are read
    q.answers.store = ahead.store();
    defer q.answers.store = q.now;
    var at = q.story.section(.fromRaw(st.section)).entry;
    var walked: usize = 0;
    while (at) |n| : (walked += 1) {
        if (walked == q.story.len(.nodes)) break;
        const node = q.story.node(n);
        const list: story_.Range, const next = switch (node.step) {
            .line => |l| .{ l.effects, l.next },
            .effects => |e| .{ e.effects, e.next },
            else => break,
        };
        try out.appendSlice(a, try run.eval.effects(cx, list, ahead));
        for (0..list.len) |k| try written.append(a, list.start + @as(u32, @intCast(k))); // safe: below a u32 length
        at = next;
    }
    return .{ .effects = out.items, .written = written.items };
}

// What a stage's condition, its effects and its lines are evaluated in, for the instance: what they make is in `a`.
fn context(q: *Quests, a: std.mem.Allocator, i: Instance, st: block.Stage) error{OutOfMemory}!run.eval.Context {
    return .{
        .story = q.story,
        .store = q.now,
        .host = q.host,
        .call = .{ .flow = run.no_flow, .owners = q.owners, .this = i.key },
        .arena = a,
        .builtins = q.builtins(),
        .roles = try q.rolesFor(a, i, st),
        .met = &q.met,
    };
}

// ---------------------------------------------------------------- the active set

// The keys a run keeps active now, each once: its current stage's `active`, and the `keeps` of every stage it
// reached. A quest names at most max_keys keys (the block's reader holds every plan to it), so `out` holds them all.
fn keysOf(q: *const Quests, r: u32, out: *[block.max_keys]u32) []u32 {
    const i = q.instanceOf(r);
    if (q.status(i) != .active) return out[0..0];
    const p = q.plan(i.quest);
    var n: usize = 0;
    if (q.current(i)) |c| for (p.stages[c.raw()].active) |t| add(out, &n, t);
    for (p.stages, 0..) |st, k| if (st.keeps.len > 0 and q.reached(i, .fromRaw(@intCast(k)))) for (st.keeps) |t| add(out, &n, t); // safe: at most max_stages
    return out[0..n];
}

fn add(out: *[block.max_keys]u32, n: *usize, key: u32) void {
    if (std.mem.findScalar(u32, out[0..n.*], key) != null) return;
    aegis.assert.invariant(n.* < out.len, "a quest names at most max_keys keys: the block's reader refuses more");
    out[n.*] = key;
    n.* += 1;
}

// The run's keys now against what they were (none where `before` is null), the active set and the events told.
fn activate(q: *Quests, r: u32, before: ?[]const u32) Error!void {
    var buf: [block.max_keys]u32 = undefined;
    const now = q.keysOf(r, &buf);
    const i = q.instanceOf(r);
    const old = before orelse &.{};
    for (old) |t| if (std.mem.findScalar(u32, now, t) == null) {
        if (q.active.take(i, t)) |key| try q.events.append(q.gpa, .{ .instance = i, .what = .{ .deactivated = key } });
    };
    for (now) |t| if (std.mem.findScalar(u32, old, t) == null) {
        const key: Active.Key = .{ .handle = q.host.refs[t], .name = q.story.thing(t).id };
        if (try q.active.give(q.gpa, i, t, key)) if (before != null) try q.events.append(q.gpa, .{ .instance = i, .what = .{ .activated = key } });
    };
}

// ---------------------------------------------------------------- the journal

/// The instance's journal: each stage it reached and each objective open, in the order written, in `out`.
pub fn journal(q: *const Quests, i: Instance, out: []Entry) []Entry {
    const p = q.plan(i.quest);
    const active = q.status(i) == .active;
    var n: usize = 0;
    for (p.stages, 0..) |st, k| {
        if (n == out.len) break;
        const id: StageId = .fromRaw(@intCast(k)); // safe: at most max_stages
        const done = q.reached(i, id);
        const open = active and !done and st.kind == .objective and for (st.after) |b| {
            if (!q.reached(i, .fromRaw(b))) break false;
        } else true;
        if (!done and !open) continue;
        out[n] = .{ .stage = id, .kind = st.kind, .open = open };
        n += 1;
    }
    return out[0..n];
}

/// A stage's journal lines, the texts of its body's lines in order, in `out`.
pub fn lines(q: *const Quests, quest: QuestId, stage: StageId, out: []story_.TextId) []story_.TextId {
    const st = q.plan(quest).stages[stage.raw()];
    var n: usize = 0;
    var at = q.story.section(.fromRaw(st.section)).entry;
    var walked: usize = 0;
    while (at) |id| : (walked += 1) {
        if (n == out.len or walked == q.story.len(.nodes)) break;
        at = switch (q.story.node(id).step) {
            .line => |l| blk: {
                out[n] = l.text;
                n += 1;
                break :blk l.next;
            },
            .effects => |e| e.next,
            else => null,
        };
    }
    return out[0..n];
}

/// A journal line for the instance, its roles and its own facts filled in: its words and the marks among them, valid
/// until the next `say`.
pub fn say(q: *Quests, words: *const story_.Strings, i: Instance, stage: StageId, text: story_.TextId, language: run.Language) (Error || run.text.Error)!Said {
    _ = q.say_arena.reset(.retain_capacity);
    q.met = null;
    const a = q.say_arena.allocator();
    const st = q.plan(i.quest).stages[stage.raw()];
    var cx = try q.context(a, i, st);
    cx.language = language;
    const filled = try run.text.fill(cx, words, text);
    const worded = try run.text.write(a, q.story, words, text, &filled);
    try run.text.move(cx, text, worded.shown);
    return .{ .words = worded.words, .marks = worded.marks };
}

const testing = @import("testing.zig");

test "a quest that starts itself is reached as its facts change, and ends at its outcome" {
    const gpa = std.testing.allocator;
    var built = try testing.build(gpa, null);
    defer built.deinit(gpa);
    const s: story_.Story = try .init(built.graph, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var memory: facts.Memory = try .init(gpa, try s.schema(arena.allocator()));
    defer memory.deinit();
    const owners: [facts.max_scopes]u64 = @splat(0);
    var q: Quests = try .init(gpa, &s, memory.store(), &run.Host.none, &owners, .{});
    defer q.deinit();
    const i: Instance = .{ .quest = q.questNamed("q").? };
    try expect.equal(@as(usize, 0), (try q.step()).events.len);
    try memory.set(s.factNamed("met").?, .{ .boolean = true });
    const first = try q.step();
    try std.testing.expect(first.events[0].what == .started);
    try expect.equal(q.stageNamed(i.quest, "noticed").?, q.current(i).?);
    // what a stage does is emitted, never applied
    try memory.set(s.factNamed("told").?, .{ .boolean = true });
    const last = try q.step();
    try expect.equal(Status.done, q.status(i));
    try expect.equal(@as(usize, 1), last.events[0].what.reached.effects.len);
    try expect.equal(@as(i64, 0), memory.get(s.factNamed("gold").?).int);
    var entries: [4]Entry = undefined;
    try expect.equal(@as(usize, 2), q.journal(i, &entries).len);
    // a quest that ran once is not started again
    try expect.failure(error.AlreadyStarted, q.start(i.quest, &.{}));
    try expect.failure(error.WrongRoles, q.start(i.quest, &.{.{ .int = 1 }}));
}

test "the quests are what the facts say, however they came to say it" {
    const gpa = std.testing.allocator;
    var built = try testing.build(gpa, null);
    defer built.deinit(gpa);
    const s: story_.Story = try .init(built.graph, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var memory: facts.Memory = try .init(gpa, try s.schema(arena.allocator()));
    defer memory.deinit();
    const owners: [facts.max_scopes]u64 = @splat(0);
    // a save in which the quest was started and noticed: nothing is said of it, and it goes on from there
    try memory.set(s.factNamed("q.@status").?, statusValue(.active));
    try memory.set(s.factNamed("q.noticed").?, .{ .boolean = true });
    var q: Quests = try .init(gpa, &s, memory.store(), &run.Host.none, &owners, .{});
    defer q.deinit();
    const i: Instance = .{ .quest = q.questNamed("q").? };
    try expect.equal(Status.active, q.status(i));
    try expect.equal(q.stageNamed(i.quest, "noticed").?, q.current(i).?);
    _ = try q.step();
    try memory.set(s.factNamed("told").?, .{ .boolean = true });
    _ = try q.step();
    try expect.equal(Status.done, q.status(i));
}
