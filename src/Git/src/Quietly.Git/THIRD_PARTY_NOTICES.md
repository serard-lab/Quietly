# Sources and attributions

The Git routing decisions and the regression scenarios refer to the local checkout of **RTK 0.49.0**, `Rust/rtk/src/cmds/git/git_cmd.rs`, Copyright RTK AI Labs, under the Apache License 2.0. The license is kept in `licenses/RTK.Apache-2.0.txt`. The fingerprints and the fourteen specialized commands inspected are in `provenance/git-source.json`.

This adaptation replaces the complete captures of the RTK wrappers with streaming record parsers and business objects. Explicitly requested formats are not confused with the default formats. Option values and separators are parsed by the Git grammar. The type of a `show` object is asked of Git, without assuming that an expression with a colon always designates a blob.

No code from `rtk-engine` is copied or linked. That component has a license distinct from that of the CLI wrapper and is not a dependency of QuietCli2.

The initial porcelain parser, the argument tokenizer and the Git metadata also come from the previous FrenchExDev QuietCli Git module. The engine's transports and SQLite adapter come from the previous QuietCli Core. Their files remain preserved; the adaptations live in the new repositories.

The adapted RTK fixtures are kept only in the companion test module, with their own provenance. No result of the new parsers is used to produce the expectations of those tests.
