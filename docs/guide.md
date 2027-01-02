# cairn in a game

For the programmer. This guide goes through a small whole game, [docs/game](game): the player carries a parcel, and
the last ferry leaves in the evening. `zig build run` there plays it. What a writer does with quests is
[the manual's chapter](manual/10-quests.md).

## Add it

cairn stands on riverrun, each at this release:

```text
bay add https://github.com/pedronaugusto/riverrun
bay add https://github.com/pedronaugusto/cairn
```

Without [bay](https://github.com/pedronaugusto/bay):

```text
zig fetch --save "git+https://github.com/pedronaugusto/riverrun#v0.3.1"
zig fetch --save "git+https://github.com/pedronaugusto/cairn#v0.3.1"
```

The story stands on riverrun too, and it must be the same one: two different ones are refused when the game is built.

The vocabulary lists what the story may use. The rows that name tide are for the game's time, and
[tide's guide](https://github.com/pedronaugusto/tide/blob/main/docs/guide.md) fetches it; leave them out in a game
without it.

```zig
const riverrun = @import("riverrun-compiler");
const cairn = @import("cairn-compiler");
const tide = @import("tide-compiler");
```

```zig
pub const packages: []const riverrun.Package = &.{
    cairn.package,
    tide.package,
};
```

The build compiles the story with cairn's compiler side, `cairn-compiler`, asked for by `riverrun.building(b)`:

```zig
const river = b.dependency("riverrun", riverrun.building(b));
const quests = @import("cairn").compiler(b.dependency("cairn", riverrun.building(b))) orelse return;
const time = @import("tide").compiler(b.dependency("tide", riverrun.building(b))) orelse return;
const story = riverrun.addStory(b, river, .{
    .files = &.{b.path("story/main.river")},
    .vocabulary = b.path("src/vocabulary.zig"),
    .packages = &.{
        .{ .name = "cairn-compiler", .module = quests },
        .{ .name = "tide-compiler", .module = time },
    },
});
b.installArtifact(story.program);
```

The game imports the runtime, `cairn`, beside `riverrun` and the compiled story:

```zig
.imports = &.{
    .{ .name = "riverrun", .module = b.dependency("riverrun", .{ .target = target, .optimize = optimize }).module("riverrun") },
    .{ .name = "cairn", .module = b.dependency("cairn", .{ .target = target, .optimize = optimize }).module("cairn") },
    .{ .name = "tide", .module = b.dependency("tide", .{ .target = target, .optimize = optimize }).module("tide") },
    .{ .name = "story", .module = story.module },
},
```

`story.program` is `riverrun`, with this vocabulary: `zig-out/bin/riverrun play story/main.river` plays the story
without the game.

## The quest

```river
== parcel (quest)
  [start host] [title "A parcel to carry"] [scope player]
facts (player):
  to: ref of person   (role)       // who it is for: the game says
= given        when { true }
  [stage] [active parcel_marked]
  A parcel from Otto's stall, for {name(to)}.
= handed_over  when { handed(to) }
  [outcome] [after given]
  The parcel is with {name(to)}.
= late         when { part = evening and not handed(to) }
  [fails]
  The last ferry has gone, and the parcel is still with you.
= put_down
  [given_up]
  You left the parcel at the stall.
```

## Load the quests

The game answers what the story asks (`name`) and gives a handle to each thing the story names. A handle is a number
of the game's own, never 0.

```zig
fn name(_: *World, _: riverrun.run.Context, who: u64) []const u8 {
    return people[@intCast(who)]; // safe: the game gives every person it asks of
}

/// The game's handle for a thing the story names: here the one mark on its map.
fn thing(_: ?*anyopaque, kind: []const u8, id: []const u8) ?u64 {
    const marked = std.mem.eql(u8, kind, "activation") and std.mem.eql(u8, id, "parcel_marked");
    return if (marked) 1 else null;
}
```

`cairn.Quests` reads the quests from the story, over the story's facts:

```zig
g.host = try .bind(gpa, &g.story, &g.world, .{ .name = World.name }, null);
errdefer g.host.deinit();
try g.host.resolveStory(gpa, &g.story, .{ .user = null, .resolve = World.thing }, null);
g.quests = try .init(gpa, &g.story, g.facts.store(), &g.host, &g.owners, .{});
```

## Start one

A quest marked `[start host]` or `[repeat]` is started by the game, with its roles in the order the story declares
them. The instance it returns is what the rest asks by.

```zig
// the game starts the quest, and says who the parcel is for
const parcel = try game.quests.start(game.quests.questNamed("parcel").?, &.{.{ .ref = miller }});
try game.step();
```

Any other quest starts itself when its first stage holds. If it has roles, the game gives them first, with `bind`.

## Step

After the facts change, `step` moves the quests on and returns what happened. The game applies the effects of each
stage reached, and shows or hides what a stage turns on.

```zig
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
```

When the answer to one of the game's queries changes, tell the quests with `bump`.

## Read the journal

`journal` gives the stages an instance reached and the objectives still open, in the order written. `lines` gives a
stage's lines, and `say` their words, with the roles filled in.

```zig
var entries: [8]cairn.Entry = undefined;
for (g.quests.journal(quest, &entries)) |entry| {
    var texts: [4]riverrun.story.TextId = undefined;
    for (g.quests.lines(quest.quest, entry.stage, &texts)) |text| {
        try g.out.print("  {s}\n", .{(try g.quests.say(&g.words, quest, entry.stage, text, .{})).words});
    }
}
```

For a stage not reached, `why` says what its condition still waits for. Each comparison comes with what its two sides
hold now, so an objective `when { count(wolf_pelt) >= 10 }` can be shown as 7 of 10. What it returns is made in the
arena it is given, and it changes nothing, so the game may ask whenever the journal is opened.

`status` says how it stands: `active`, `done`, `failed` or `given_up`.

## Give one up

When the player puts a quest down, the game calls `giveUp` with the instance. The quest is over at once: what it kept
on the map goes, and nothing reaches a stage of it from then on. The call returns what happened, as `step` does, and
the game does the same with it: the effects of the part the quest marks `[given_up]`, if it writes one, then the keys
to hide. Apply them before the game saves.

```zig
/// The player puts a quest down.
fn putDown(g: *Game, quest: cairn.Instance) !void {
    try g.did(try g.quests.giveUp(quest));
}
```

What the quest did before is not undone. The story takes back what it wants back, under `[given_up]`. `start` takes a
quest given up again: its own facts and stages start anew, and the story's facts stay as they are. A quest that is not
under way is refused with `NotUnderWay`.

## Save

A quest is kept in the story's facts, so saving the facts saves the quests.

```zig
const facts = try arena.alloc([]const u8, g.story.len(.scopes));
for (facts, 0..) |*bytes, scope| {
    var written: std.Io.Writer.Allocating = .init(arena);
    try riverrun.facts.snapshot.write(&g.facts, &written.writer, .fromRaw(@intCast(scope)), g.story.hash()); // safe: a story's scopes are few
    bytes.* = written.written();
}
return .{ .facts = facts, .time = try tide.snapshot.write(&g.time, arena) };
```

After the facts are back, `restored` has the quests read them again:

```zig
fn restore(g: *Game, saved: Save, arena: std.mem.Allocator) !void {
    for (saved.facts, 0..) |bytes, scope| {
        _ = try riverrun.facts.snapshot.read(&g.facts, arena, .fromRaw(@intCast(scope)), g.story.hash(), bytes); // safe: as saved
    }
    _ = try tide.snapshot.restore(&g.time, saved.time);
    try g.quests.restored();
}
```

## What it prints

```text
The map shows parcel_marked.
Last ferry over! Last one tonight!
The map no longer shows parcel_marked.
A parcel to carry (failed)
  A parcel from Otto's stall, for Mrs Miller.
  The last ferry has gone, and the parcel is still with you.
The map no longer shows parcel_marked.
A parcel to carry (done)
  A parcel from Otto's stall, for Mrs Miller.
  The parcel is with Mrs Miller.
The map no longer shows parcel_marked.
A parcel to carry (given_up)
  A parcel from Otto's stall, for Mrs Miller.
  You left the parcel at the stall.
```

Moving the clock is tide's. [Its guide](https://github.com/pedronaugusto/tide/blob/main/docs/guide.md) goes through
that.
