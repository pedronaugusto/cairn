# Changelog

All notable changes are documented here, following Keep a Changelog 1.1.0.

## [Unreleased]

## [0.3.1] - 2027-01-02

### Changed

- Pins riverrun 0.3.1 and tide 0.3.1; developed on preflight 0.29.0.

## [0.3.0] - 2026-12-29

### Breaking

- `Quests.say` returns a `Quests.Said`, the words and the marks among them, where it returned the words: write
  `(try quests.say(…)).words`.
- `Quests.Status` (`Status`), `Event.What` (`Quests.Event.What`) and `block.Kind` have a member `given_up`, and `block.Call` one
  `reached`: a `switch` that lists them all names it.
- `Quests.Error` (`Error`) has `NotUnderWay`, and so has what gives it: `Quests.init`, `Quests.restored`,
  `Quests.start`, `Quests.bind`, `Quests.step`, `Quests.bump` and `Quests.say`.
- `Quests.start` takes a quest that runs once and was given up, and starts it anew; one that is under way, done or
  failed is `AlreadyStarted` as before.
- `reached` in a quest is cairn's builtin: a query of that name the story declares is not asked there.
- The block is version 3 (`block.version`): a story is compiled again. `block.Quest.fresh` is new in it, with a default,
  and so is `read.Quest.refused` in `cairn-compiler`.
- A quest's `@status` lists `given_up` before `bound`. Saves name the value, so one made before reads as it was.
- cairn is written for the riverrun after 0.2.3: a tree with rows the reader refused, marks among words, and conditions
  with names.

### Added

- `Quests.giveUp`: a quest under way is given up at the game's word, at once, and says what it did as a step does. What
  that takes back is the quest's to say, in a part tagged `[given_up]` with no condition. `Quests.start` takes one that
  runs once again: its own facts start anew, the story's stay. In a play, `:give_up QUEST`.
- `reached(stage)`: 1 once a stage of the quest is reached, 0 until then, so any two of three are
  `reached(a) + reached(b) + reached(c) >= 2`, in a condition, a journal line or an effect. The checks decide it.
- `Quests.why`: why an instance has not reached a stage. What its condition waits for is told part by part, in the
  story's words, with what a comparison's sides hold now (`cairn.why.Need`); or that it is reached, over, not started
  or the next step's. In a play, `:why QUEST`.
- `graph` in `cairn-compiler`: a checked story's quests as a graph, each stage with what it comes after and what its
  condition reads, across quests; the facts, queries and visits that drive them, and where the story sets those facts.
  `graph.write.dot` and `graph.write.mermaid` write it for Graphviz and for Mermaid.
- `Quests.Said` (`cairn.Said`): a journal line's marks, `The [wave]river[/wave] moved.`, each by its key, its values
  and the bytes of the words it is on.
- A quest's checks see through a condition with a name: two endings one keeps apart, and a quest stuck by one, are
  decided as if its words were written there.
- What the reader refused of a quest is told once: no second error follows from a refused row, and a quest is not said
  to be stuck, or never to end, for a row that is missing.

### Changed

- Pins aegis 0.7.0, riverrun 0.3.0 and tide 0.3.0.

## [0.2.3] - 2026-12-27

### Changed

- Pins riverrun 0.2.3.

## [0.2.2] - 2026-12-27

### Added

- `docs/game`, a small whole game with quests, its time kept by tide, and [docs/guide.md](docs/guide.md), which goes
  through it: add cairn, start a quest, step it, read its journal, save. Its `riverrun` program plays every chapter
  of riverrun's manual, whose stories it installs.
- The README has a Usage, a quest run and its journal read.
- The package carries the stories of the manual's quests chapter (`docs/manual/stories`, `docs/manual/mistakes`).

### Changed

- Pins riverrun 0.2.2.
- The README's fetch lines name the release, and the release of riverrun it stands on.
- The manual's quests chapter opens with what puts cairn in a game, and its stories are written for the vocabulary of
  `docs/game`.
- Every name a module exports has a doc comment.

## [0.2.1] - 2026-12-25

### Changed

- Pins riverrun 0.2.1.

### Fixed

- cairn compiles for 32-bit targets, WebAssembly among them, where the riverrun 0.2.0 it pinned stopped at an alignment error.

## [0.2.0] - 2026-12-25

### Breaking

- `Quests.Error` has `WrongCount`: a save whose count of a repeat quest's instances is below 0 or past
  `facts.max_keys` is refused by it, in `init`, `restored` and `start`.
- A quest's `@status` has a fifth value, `bound`, for one that starts itself, was given its roles and has not started;
  `status` gives `idle` for it. A story is compiled again (the block is version 2), and a quest given its roles in a
  save made before this, and not started, is listed by `unbound` to be given them again.
- What a `since` counts from is kept as the least an int holds when it is 0, so that 0 says it was not taken. In a
  save made before this, a `since` counted from 0 counts from the load.
- `Quests.Error` has `HostStarts`: `bind` for a quest that never starts itself, a `[start host]` or a repeat quest, is
  refused by it, where a `[start host]` quest was taken for given its roles. Its roles are given by `start`.
- `Active.take` takes no allocator and cannot fail.
- The effects of a step are each worked out over what those before them leave, as the host applies them:
  `[a = 1] [b = a]` sets both to 1, where `b` was given what `a` held before the step, and a stage reads what the
  stages said before it do.
- `Error`, which is `Quests.Error`, has `NotUtf8` too, for a text role that is not UTF-8. A `switch` that lists every
  error names it with `WrongCount` and `HostStarts`, whichever call it is of (`Quests.init`, `Quests.restored`,
  `Quests.start`, `Quests.bind`, `Quests.step`, `Quests.bump`, `Quests.say`). A `Quests` has more fields, which
  `init` makes as before.

### Changed

- Pins aegis 0.6.0 and riverrun 0.2.0.

### Fixed

- A `since` a patch adds over a stage a save had reached counts from the load, where it counted from 0 and a deadline
  failed at once a quest accepted days before; a `before(a, b)` it adds holds where the save reached `a` and never `b`.
- A quest that had ended is mended at the load as an active one is, for its journal is still read: its current stage,
  where a patch took it away, and the `since` and `before` a patch added.
- A repeat quest's count of instances is held to what it can be before it is counted to or added to, and `start`
  writes a quest's facts all or none: a role's value its fact cannot hold is refused, by `start` and by `bind`, before
  anything is written.
- `start` of a quest that `bind` gave its roles watches every stage for the roles it is started with, its first ones
  among them.
- A quest that starts itself is given any value of a role's kind, a 0 or a false among them, and a role whose int
  starts past 0 is not taken for given before `bind` gives it.
- A quest whose facts could not be declared, for its name is too long or the story has as many facts as it may, is told
  as that; the checker crashed.
- A condition nested so deep that it holds more than 64 values at once is left undecided by the check, and refused by
  the compiler; the checker crashed.
- A stage is watched however many `since` and `before` its condition joins.
- A block whose stage calls `since` or `before` over another quest's stages, or reads a role as a fact of another kind
  than the quest's, is refused when it is loaded: `error.NotThisStory`.
- A quest is explored from each `one of` at its first value, and one that takes a value leaves the one it held, so what
  the check says can never be reached, or get stuck, is so.
- Two endings on two values of one `one of` are not refused as able to hold at once: a fact holds one value, and
  always one.
- A stage of shared rules reads the quest's roles in its lines and its effects as in its condition, and is inherited by
  a quest that has every one of them. Following the rules by tag brings the stages that read no role, as documented.
- The dependency index has the stages that read a fact through `since`, `before` or `since_changed`, and each stage
  once however many facts it reads.
- A step that returns an error loses nothing. An instance is moved whole, its facts and its effects, or not at all; one
  that could not move is tried again at the next step, the others have moved, and what they did is said by the next
  step. A stage a `(moment)` brought on is still reached once its instance can move, though the moment is over. A query
  that could not answer leaves every condition of its step to be evaluated again.
- What a stage does reads the value of the `(moment)` that brought it on, `[heard = noise]`, at once and when its
  instance could move only later; it read the value the moment starts at.
- A quest sees a `(moment)` that the story's rules see too, whichever are stepped first, in a game and in
  `riverrun play`: the first to step ended it for the other, so in a play a quest never saw one.
  `Quests` kept and never stepped keep every moment on: let them go with `deinit`.
- A stage a `(moment)` brought on in a step that met two endings is reached once they come apart, and does what it
  does; it was lost with them.
- A text role that is not UTF-8 is refused by `start` and `bind` with `NotUtf8`, before anything is written.
- Under a budget nothing is reached until every condition that may have changed is evaluated, so stages whose
  conditions come to hold together are reached together, and `before` and two endings are the same whatever it is.

## [0.1.1] - 2026-12-20

### Changed

- Pins riverrun 0.1.1 and aegis 0.5.1.
- Development on preflight 0.23.1, the workflow generated for it; `site` in ci/preflight.json says what the package
  is in a release's `site.json`.

## [0.1.0] - 2026-12-20

### Added

- Quests written in `.river` files and run over riverrun's facts: stages, objectives, outcomes and failures,
  latching or `live`, ordered by `after`, with `since` and `before`.
- Roles given when a quest starts, repeat quests with an instance per thing of the quest's own kind, and rules many
  quests share, inherited by the roles they read.
- Evaluation only where what a stage reads has changed; everything kept as the story's facts, so quests save and
  restore with the rest.
- Checks when compiling: each stage's kind, `after`, roles, endings that can hold at once, stages that read each
  other round, and quests that can get stuck, reported with the way there.
- A quest names at most 64 activation keys in its stages' `active` and `keeps` together, each counted once: the
  checker, the compiled block and the runtime hold the same bound, so a run never drops a key.
- The game's calls as play commands in `riverrun play`: `:start` and `:bind`, with `--call` on the command line.
- The manual's chapter on quests, [docs/manual/10-quests.md](docs/manual/10-quests.md), every block held by the
  test step.

### Changed

- Pins aegis 0.5.0 and riverrun 0.1.0, and requires Zig 0.17.1 (`minimum_zig_version`), the
  family's Zig; development on preflight 0.21.1 and shakedown 0.8.0, with the release tier's Linux legs laid out by
  their measured seconds (`legs_seconds` in ci/workflow.json).
- preflight is a development dependency alone, where `.dependencies` listed it too: a game that depends on cairn
  no longer fetches preflight and its tools.
- The block's property over any bytes runs under shakedown's `check`, where it ran on `std.testing.fuzz`: a failure
  shrinks to a tape that replays it.
