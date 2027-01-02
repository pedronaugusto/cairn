# cairn

cairn runs quests written in `.river` files, over riverrun's facts: what a player is trying to do, how far they have
got, how it ended, and what the world shows because of it.

- Stages reached when their conditions over the facts hold: stages, objectives, outcomes and failures, latching or
  `live`, ordered by `after`; `since` counts from a stage, `before` orders two, and `reached` counts stages, for a
  quest that asks for any two of three.
- Given up at the player's word, with what that takes back said by the quest itself, and taken again from its start.
- Roles given when a quest starts, and quests that repeat, each instance kept per a thing of the quest's own kind;
  rules many quests share, inherited by the roles they read.
- Evaluated by riverrun's react layer only where what a stage reads has changed: a fact, a key of a fact kept per
  thing, a query's stamp, or a clock reaching the number it is compared with.
- Everything kept as the story's facts, so quests save and restore as the rest do and a save survives a patch; the
  active set and the journal derived from them.
- Checked when compiling: each stage's kind, `after`, roles, endings that can hold at once, stages that read each
  other round through a live one, and quests that can get stuck, reported with the way there.
- Written in a story's `.river` files and registered with a story's build as one package, `cairn.package`, whose
  compiler side is the `cairn-compiler` module, from `compiler(dep)` in cairn's `build.zig`, on the one riverrun a
  story's build stands on; run by `cairn.Quests`.
- Why a stage is not reached: the parts of its condition that do not hold, as the story writes them, with what each side
  of a comparison is now, `7` of `10`.
- Drawn: a story's quests as a graph, for Graphviz or Mermaid or as data, with what each stage comes after and reads,
  the facts and queries that drive it, and the scenes that set those facts: `graph` in `cairn-compiler`.
- Played without the game by `riverrun play`, as the game runs them: a stage reached is told as it happens, with
  its journal lines and its effects, and a quest that starts itself is given a stand-in for each role.

A programmer starts with the guide, [docs/guide.md](docs/guide.md). A writer learns quests from riverrun's manual,
whose chapter on them is cairn's: [docs/manual/10-quests.md](docs/manual/10-quests.md). The design is
[docs/design.md](docs/design.md).

## Install

Requires Zig 0.17.1. cairn stands on riverrun, each at this release:

```sh
bay add https://github.com/pedronaugusto/riverrun
bay add https://github.com/pedronaugusto/cairn
```

Without [bay](https://github.com/pedronaugusto/bay):

```sh
zig fetch --save "git+https://github.com/pedronaugusto/riverrun#v0.3.1"
zig fetch --save "git+https://github.com/pedronaugusto/cairn#v0.3.1"
```

The runtime is the `cairn` module, on aegis and riverrun. A story's build lists `cairn.package` in its vocabulary and
hands `cairn.compiler(dep)` to riverrun's `addStory` as the `cairn-compiler` package, both on the riverrun the build
stands on.

## Usage

```zig
const std = @import("std");
const cairn = @import("cairn");
const riverrun = @import("riverrun");

/// Runs the story's `errand` as the needles go from the stall to the mill, and writes its journal.
pub fn run(gpa: std.mem.Allocator, story: *const riverrun.story.Story, words: *const riverrun.story.Strings, facts: riverrun.facts.Store, out: *std.Io.Writer) !void {
    const owners: [riverrun.facts.max_scopes]u64 = @splat(0);
    var quests: cairn.Quests = try .init(gpa, story, facts, &riverrun.run.Host.none, &owners, .{});
    defer quests.deinit();
    const errand: cairn.Instance = .{ .quest = quests.questNamed("errand").? };

    // the game changes a fact, and the quest moves on: in the player's coat, then at the mill
    for ([_]u16{ 1, 2 }) |place| {
        try facts.set(story.factNamed("needles").?, .{ .one_of = place });
        for ((try quests.step()).events) |event| if (event.what == .reached) {
            for (event.what.reached.effects) |effect| _ = try riverrun.facts.apply(facts, effect);
        };
        try out.print("{t}\n", .{quests.status(errand)});
    }

    // the journal: what each stage it reached wrote, in order
    var entries: [8]cairn.Entry = undefined;
    for (quests.journal(errand, &entries)) |entry| {
        var texts: [4]riverrun.story.TextId = undefined;
        for (quests.lines(errand.quest, entry.stage, &texts)) |text| {
            try out.print("- {s}\n", .{(try quests.say(words, errand, entry.stage, text, .{})).words});
        }
    }
}
```

The story it runs, compiled by the game's build:

```river
facts:
  needles: one of at_the_stall, in_your_coat, at_the_mill   (game)

== errand (quest)
  [title "Needles for the mill"]
= taken        when { needles = in_your_coat }
  [stage]
  Otto gave you a card of needles for the mill.
= delivered    when { taken and needles = at_the_mill }
  [outcome] [after taken]
  You left the needles at the mill.
```

It writes:

```text
active
done
- Otto gave you a card of needles for the mill.
- You left the needles at the mill.
```

[docs/game](docs/game) is a small whole game with its build and its vocabulary, and tide for its time: `zig build run`
there plays it.

## Scope

cairn keeps quests as the story's facts and adds no store, save format or network of its own; it keeps no time
(any clock fact that never goes back serves) and draws nothing.

## Testing

`bay test` runs the unit suite: stages, roles, repeats and inherited rules; the checks on compiled stories through
riverrun's `addStory`; a story told to each of its endings; properties of the compiled block (a plan written
reads back as itself, and any bytes read to a plan or are refused, a block whole or not at all); and the
manual's chapter, its stories checked and every run it shows pinned (`bay dev manual-test` alone).

## Stability

cairn is 0.x and tracks Zig 0.17.x. A breaking change comes only in a minor release
(0.1 to 0.2), with a CHANGELOG entry saying what changed and what to write instead; a
patch release never breaks.

## Licence

MIT. See [LICENSE](LICENSE).
