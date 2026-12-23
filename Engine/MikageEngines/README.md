# MikageEngines

One library for the Rust engines that draw with wgpu: Siglus, FVP, BGI, YU-RIS, CMVS, SoftPAL and Silky. Each used to be a framework of its own with its own copy of wgpu, naga, egui, the audio and image crates and Rust's standard library. Linked together they share one copy, which makes the app about 27 MB smaller.

Every engine keeps its own repository, C interface and header. This crate only depends on them, so linking it exports all of their functions, and holds what a library can have only one of:

- **The logger** (`src/logging.rs`). `mikage_engines_set_log_callback` takes the log records of Siglus, FVP, YU-RIS and SoftPAL and says which engine each one is from. BGI, CMVS and Silky keep callbacks of their own.
- **The allocator.** rfvp would replace it for the whole library through its `mimalloc` feature, which is off here.

`scripts/build-engines-ios.sh` builds `build/MikageEngines.xcframework`. It needs Rust with the `aarch64-apple-ios` and `aarch64-apple-ios-sim` targets, Java (for Ruffle, which plays BGI's Flash movies) and `build/FFmpeg.xcframework`.

## What the engines have to agree on

- **wgpu**: all seven use 30.0.2. A second version would be linked beside the first.
- **Crate types**: a crate this one links has to build as an `rlib`.
- **Vendored crates**: two engines can't both carry a crate of the same name and version, so the forks give theirs versions of their own (`na_mpeg2_decoder`, `na_wmv_player`, `wmv-decoder`, `game-network`).
- **Exact versions** (`=1.2.3`): two different ones for the same crate can't be met.

## After an engine changed

`Cargo.lock` here takes its versions from the engines' own lock files. When one of those changed, run `python3 scripts/update-engines-lock.py` and commit the result.

A new version of one engine rebuilds the whole library, but only that engine and the final link are compiled again. When a new version of one engine doesn't build, keep its submodule at the last commit that did; the others can move on.
