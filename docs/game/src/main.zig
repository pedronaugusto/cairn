//! An evening at the landing: the game gives the player a parcel to carry,
//! moves its clock on until the last ferry has gone, and goes back to when
//! the parcel was given.

const std = @import("std");
const riverrun = @import("riverrun");
const cairn = @import("cairn");
const tide = @import("tide");
const compiled = @import("story");

/// The people the game knows, each by its place here. No thing is 0.
const people = [_][]const u8{ "nobody", "Mrs Miller" };
const miller = 1;

/// What the story asks the game.
const World = struct {
    fn name(_: *World, _: riverrun.run.Context, who: u64) []const u8 {
        return people[@intCast(who)]; // safe: the game gives every person it asks of
    }

    /// The game's handle for a thing the story names: here the one mark on its map.
    fn thing(_: ?*anyopaque, kind: []const u8, id: []const u8) ?u64 {
        const marked = std.mem.eql(u8, kind, "activation") and std.mem.eql(u8, id, "parcel_marked");
        return if (marked) 1 else null;
    }
};

const Game = struct {
    out: *std.Io.Writer,
    story: riverrun.story.Story,
    words: riverrun.story.Strings,
    facts: riverrun.facts.Memory,
    world: World = .{},
    host: riverrun.run.Host,
    owners: [riverrun.facts.max_scopes]u64 = @splat(0),
    quests: cairn.Quests,
    time: tide.Tide,
    session: riverrun.run.Session,

    /// The story loaded, the game bound to it, and its quests and time read. The game stays where it is made: the
    /// quests and the session point into it.
    fn init(g: *Game, gpa: std.mem.Allocator, arena: std.mem.Allocator, out: *std.Io.Writer) !void {
        g.* = .{ .out = out, .story = try .init(compiled.graph, .{}), .words = try .init(compiled.words, .{}), .facts = undefined, .host = undefined, .quests = undefined, .time = undefined, .session = undefined };
        g.facts = try .init(gpa, try g.story.schema(arena));
        errdefer g.facts.deinit();
        g.host = try .bind(gpa, &g.story, &g.world, .{ .name = World.name }, null);
        errdefer g.host.deinit();
        try g.host.resolveStory(gpa, &g.story, .{ .user = null, .resolve = World.thing }, null);
        g.quests = try .init(gpa, &g.story, g.facts.store(), &g.host, &g.owners, .{});
        errdefer g.quests.deinit();
        g.time = try tide.fromStory(gpa, &g.story, g.facts.store(), .{});
        errdefer g.time.deinit();
        try g.time.sync();
        g.session = try .init(gpa, &g.story, &g.words, g.facts.store(), &g.host, .{ .builtins = g.quests.builtins() });
    }

    fn deinit(g: *Game) void {
        g.session.deinit();
        g.time.deinit();
        g.quests.deinit();
        g.host.deinit();
        g.facts.deinit();
    }

    /// Lets the quests see the facts as they are now, and does what they reached.
    fn step(g: *Game) !void {
        try g.did(try g.quests.step());
    }

    /// Does what the quests did: their effects, and what the map shows.
    fn did(g: *Game, done: cairn.Step) !void {
        for (done.events) |event| switch (event.what) {
            .reached => |reached| for (reached.effects) |effect| {
                _ = try riverrun.facts.apply(g.facts.store(), effect);
            },
            .activated => |key| try g.out.print("The map shows {s}.\n", .{key.name}),
            .deactivated => |key| try g.out.print("The map no longer shows {s}.\n", .{key.name}),
            .started, .left, .ended, .given_up => {},
        };
    }

    /// The player puts a quest down.
    fn putDown(g: *Game, quest: cairn.Instance) !void {
        try g.did(try g.quests.giveUp(quest));
    }

    /// Moves the clock on, tells what came due, and lets the quests see it.
    fn wait(g: *Game, hours: u64) !void {
        const hour = g.time.clockNamed("hour").?;
        var room: [8]tide.Due = undefined;
        var moved = try g.time.advance(hour, hours, &room);
        while (true) {
            if (moved.unwritten) |refused| return refused;
            for (moved.due) |due| try g.tell(.fromRaw(@intCast(due.key))); // safe: every key is a section the story scheduled
            moved = try g.time.advance(hour, moved.left orelse break, &room);
        }
        try g.step();
    }

    /// Says a scene, to its end.
    fn tell(g: *Game, scene: riverrun.story.SectionId) !void {
        try g.session.start(.fromRaw(0), scene);
        while (true) switch (try g.session.next(.fromRaw(0))) {
            .line => |line| try g.out.print("{s}\n", .{line.text}),
            .effects => |effects| for (effects) |effect| {
                _ = try riverrun.facts.apply(g.facts.store(), effect);
            },
            .end => return,
            .choices, .action => return error.NotOfThisStory, // its scenes offer none
        };
    }

    /// The quest's page in the journal: its title, what was written, and how it stands.
    fn journal(g: *Game, quest: cairn.Instance, arena: std.mem.Allocator) !void {
        const tags = g.story.section(g.story.sectionNamed("parcel").?).tags;
        const title = g.story.tagValue(g.story.tagNamed(tags, "title").?.values.start).line.?;
        try g.out.print("{s} ({t})\n", .{ (try g.words.words(arena, title)).?, g.quests.status(quest) });
        var entries: [8]cairn.Entry = undefined;
        for (g.quests.journal(quest, &entries)) |entry| {
            var texts: [4]riverrun.story.TextId = undefined;
            for (g.quests.lines(quest.quest, entry.stage, &texts)) |text| {
                try g.out.print("  {s}\n", .{(try g.quests.say(&g.words, quest, entry.stage, text, .{})).words});
            }
        }
    }

    /// The facts of every scope, the quests' among them, and the time.
    fn save(g: *Game, arena: std.mem.Allocator) !Save {
        const facts = try arena.alloc([]const u8, g.story.len(.scopes));
        for (facts, 0..) |*bytes, scope| {
            var written: std.Io.Writer.Allocating = .init(arena);
            try riverrun.facts.snapshot.write(&g.facts, &written.writer, .fromRaw(@intCast(scope)), g.story.hash()); // safe: a story's scopes are few
            bytes.* = written.written();
        }
        return .{ .facts = facts, .time = try tide.snapshot.write(&g.time, arena) };
    }

    /// The facts first, then the time, which writes its own; then the quests, which read them.
    fn restore(g: *Game, saved: Save, arena: std.mem.Allocator) !void {
        for (saved.facts, 0..) |bytes, scope| {
            _ = try riverrun.facts.snapshot.read(&g.facts, arena, .fromRaw(@intCast(scope)), g.story.hash(), bytes); // safe: as saved
        }
        _ = try tide.snapshot.restore(&g.time, saved.time);
        try g.quests.restored();
    }
};

const Save = struct { facts: []const []const u8, time: []const u8 };

pub fn main(init: std.process.Init) !void {
    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const arena = init.arena.allocator();
    var game: Game = undefined;
    try game.init(init.gpa, arena, &stdout.interface);
    defer game.deinit();

    // the game starts the quest, and says who the parcel is for
    const parcel = try game.quests.start(game.quests.questNamed("parcel").?, &.{.{ .ref = miller }});
    try game.step();
    const saved = try game.save(arena);

    // the evening comes, and the parcel is late
    try game.wait(18);
    try game.journal(parcel, arena);

    // back to when it was given, and this time it is handed over
    try game.restore(saved, arena);
    try game.facts.setKey(game.story.factNamed("handed").?, miller, .{ .boolean = true });
    try game.step();
    try game.journal(parcel, arena);

    // back again, and the player puts it down
    try game.restore(saved, arena);
    try game.putDown(parcel);
    try game.journal(parcel, arena);
    try stdout.interface.flush();
}
