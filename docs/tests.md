# Tests

`ctest --test-dir build` runs everything; nothing needs ECL. `tests/`
mirrors `src/`: `tests/isa/<isa>`, `tests/sys/ps3/{lv2,loader,auto}`,
`tests/isel`, `tests/rec`, `tests/present`, `tests/core`; `tests/lower`
lowers the areas to C, `tests/reader`, `tests/eval` and `tests/reject`
check ctil itself. Each area directory has a `tests.cmake` that
`tests/CMakeLists.txt` includes.

## Game content

Nothing of a game or of a console's firmware is committed (docs/design.md,
"Game content"): no executables, shader or microcode programs, textures,
audio, disc sectors or BIOS images, and no listings, disassemblies or dumps
of them, whether in a test's source, a golden file or a fixture. The kit
cannot distribute them.

* A test that needs a game takes its image from a cache variable
  (`XSPE_TEST_DISC`, `XSPE_TEST_PS1_DISC`, ...), reads it at test time
  (into the build tree when something must be extracted, as `mips_disc`
  extracts its executable), and is skipped when the image is absent.
* Golden files of such tests hold only what the kit computed: frame and
  state hashes, counts, timings, the names of HLE functions called. Pad
  scripts are ours and may be committed.
* Test programs are written for the test (assembled from the description,
  or generated at random), never taken from a game. A program dumped from
  a game to reproduce a bug stays outside the tree (a local directory or
  the build tree), and the committed test reproduces the behaviour with a
  program of its own.

## Golden tests

Most tests run ctil and compare what comes out with a checked-in file
(`tests/goldcmp.cmake`). Before the comparison the build tree becomes
`<bin>` and the source tree `<src>`, so the files do not depend on where
the checkout lives. A mismatch leaves the output in
`build/tests/golden/<file>.got` and prints the `diff -u` to run.

* **ctil's own checks** (`ctil_golden`): `tests/reader/*.lisp` through
  `ctil --read`, `tests/eval/*.lisp` through `ctil --eval`, and
  `tests/reject/*.lisp` (after `src/core`) through `ctil --emit`. Each
  `.out` beside its input holds stdout, then stderr, then the exit status
  as `[exit N]`. `basic.lisp` and `package.lisp` cover what ctil accepts;
  the `err_*.lisp` files and `tests/reject/` what it rejects, with the
  message and status it gives (an unsupported form, FLET or a special
  binding in lowered code, a declaration's type, an undefined function at
  lowering...). A new `err_*.lisp` or `reject/*.lisp` is picked up by the
  next configure.
* **Evaluation tests** (`xspe_eval_test(name files...)`, with
  `${XSPE_CORE}` or `${XSPE_LISP}` first): description files and a test
  file through `ctil --eval`, against `tests/golden/<name>.out` (output and
  exit status). The test files check themselves where they can (an error
  shows as `[exit 1]`) and print what they computed.
* **Lowering tests** (`xspe_lower_test(name files...)`, `tests/lowcmp.cmake`):
  `ctil --emit`, the C compiled with `-Wall -Wextra -Werror` against the
  unix resolute and run; it must exit 0, and its stdout and stderr must be
  `tests/golden/lower_<name>.out`. `rec_diff`, `lower_x86` and `vk_trace`
  (the emitter against a trace resolute) are the same kind. The C prefix is
  the build's `XSPE_PREFIX` (`tests/prefix.cmake`).
* `spirv_module_val` compares the module `tests/isa/spirv/module.lisp`
  writes with `tests/golden/spirv_module_val.spv` and runs `spirv-val` on it.

All golden tests carry the label `golden`.
A test that takes minutes on the build machine also carries the label
`slow` (`set_property(TEST name APPEND PROPERTY LABELS slow)`), so that a
quick run can leave it out: `ctest -LE slow`. Today: `voodoo_combine`
(the combine matcher's search and proofs, about 9 minutes).

### Accepting new output

```sh
cmake -B build -DXSPE_ACCEPT=ON && ctest --test-dir build -L golden -j3
cmake -B build -DXSPE_ACCEPT=OFF
git diff tests/          # review every change before committing it
```

With `XSPE_ACCEPT=ON` the golden tests write their files instead of
comparing (`-R <name>` limits it to some). A lowered program that fails to
compile or exits non-zero still fails. The files in `tests/golden/` hold
the output of the default build selection (`XSPE_PPC_MODEL`,
`XSPE_COST_CPU`, `XSPE_COST_GPU`, ...); a build that selects other models
sets `-DXSPE_GOLDEN_DIR=<dir>` and accepts its own there.

## The ECL oracle

ctil is meant to implement a subset of Common Lisp, and ECL is the
reference: where they differ, ctil is wrong. A golden file only records
what ctil printed when it was accepted, so after a change to ctil's
evaluator or to the CL semantics a description relies on, check against
ECL deliberately:

```sh
cmake -B build -DXSPE_ECL_ORACLE=ON && ctest --test-dir build -L oracle -j3
```

`XSPE_ECL_ORACLE` (default OFF; only then is `ecl` looked for) adds the
cross-checks, with the label `oracle`:

* `<name>_ecl` for every evaluation test (`tests/eclcmp.cmake`: ctil and
  ECL load the same files and must print the same) and `eval_*_ecl`;
* `lower_<name>_ecl`, `rec_diff_ecl` and `vk_trace_ecl`: the generated C
  against the files loaded in ECL (the test files end with `#-ctil (main)`
  so that ECL runs the entry);
* `spirv_module_val_ecl`: the module ECL writes against ctil's.

## Other tests

* **Generated Lisp** (`src/isa/*/gen/`, and the cost models in `src/isa/*/cost/`,
  `cost_regen`, which also needs `-DXSPE_UCAS_DIR`) is checked against its generator when
  the inputs are available (`-DXSPE_REGEN=ON`, inputs from `cpmfile.json`;
  `CPM_SOURCE_CACHE` may point at an existing cache).
* `rec_bench` prints the recompiler's speed.
* **Inputs git never holds** (a disc, a ROM, a suite's checkout) are named by a variable
  (`tests/input.cmake`): empty, what needs it is left out and configure says so; a path
  that does not exist stops configure, naming the variable and its value. Nothing is
  skipped at run time for a missing input.
* **Vulkan** (`vk_layout`, `vk_resolute`, `present_gpu`, `present_sdl3`)
  run where the headers, the library or a device are found.
* **PS3 autotests** (`tests/sys/ps3/auto/`, `auto_<name>`, label `auto`) boot the prebuilt programs of a
  [RPCS3/ps3autotests](https://github.com/RPCS3/ps3autotests) checkout
  (`-DXSPE_AUTOTESTS=<dir>`; the fork with `tests/rsx` and `lv2/sys_semaphore`)
  in the emulator binary (`--no-gpu --deterministic`, [run.md](run.md)) and
  compare their TTY output or `/app_home/output.txt` with the `.expected` of
  a real PS3, as its `run-tests.py` does. A run leaves `log.txt`, `tty.log`,
  the files written (`fs/`) and, on a mismatch, `got.txt` in
  `build/tests/auto/<name>/`. Known failures are listed, with the reason, in
  `tests/sys/ps3/auto/tests.cmake`.
The autotests run the `kit` target ([run.md](run.md)), which `cmake --build
build` builds with everything else.

## Discs: Amberlith

The disc paths (a CUE and its BIN, an ISO and its SYSTEM.CNF, a PS3 disc's `PS3_GAME`) are
tested on Amberlith (scarletnx/amberlith), a test program whose releases carry it as each
machine's disc: `tests/amberlith/release.cmake` pins one release, each image by its sha256.
In that machine's build (label `amberlith`, `tests/amberlith/tests.cmake`), each test holds
the image it is given to the pin (an image that differs is an error naming both sha256),
boots it headless and deterministic, and compares Amberlith's report with its file in
`tests/golden`, which names every case that did not pass:

* `amberlith_ps1_disc` (`XSPE_TEST_AMBERLITH_PS1_CUE`, the release zip's `amberlith.cue`
  unpacked beside its BIN): the run to its summary.
* `amberlith_ps2_disc` (`XSPE_TEST_AMBERLITH_PS2_ISO`): the run to its summary.
* `amberlith_ps3_disc` (`XSPE_TEST_AMBERLITH_PS3_ISO`): Amberlith's judge runs its references in
  every mode, hours in the binary, so the run stops after a fixed count of instructions and the
  cases reported by then are compared; its golden file names the last.
  `amberlith_ps3_disc_full` runs it to its summary (`-DXSPE_TEST_AMBERLITH_PS3_FULL=ON`), with
  the mode file `quick` under `--fs-root` (`dev_hdd0/game/AMBR00001/USRDIR/mode`).

`amberlith_disc_check` checks the pin itself, in every build.

## Game runs

A run of a real disc or ROM is not a test: the suite runs anywhere from the repository
alone. The game runs stay for real games. Each is a build target, `gamerun_<name>`, registered when its image is given
(`tests/input.cmake`), run with `cmake --build build --target gamerun_<name>`:

* `gamerun_kit_disc`: the binary boots `XSPE_TEST_DISC` headless and deterministic for
  120 flips and requires 100 at least, with no call of an unknown import or of an HLE
  function without a body (`tests/sys/ps3/loader/kitdisc.cmake`; the frames stay in
  `build/tests/kit_disc/frames`).
* `gamerun_rec_disc`: the same image in the lowered program, interpreted and recompiled;
  both runs must end alike.
* `gamerun_ps1_disc`, `gamerun_ps1_game`, `gamerun_ps1_game_raster` (`XSPE_TEST_PS1_CUE`),
  `gamerun_ps2_disc`, `gamerun_ps2_disc_3d` (`XSPE_TEST_PS2_DISC`) and `gamerun_n64_rom`
  (`XSPE_TEST_N64_ROM`): frame hashes against their files, as below.
* `gamerun_vita_game` and `gamerun_vita_game_gxm` (`XSPE_TEST_VITA_GAME`, a game's
  folder): the loader's counts and image hash (`tests/sys/vita/game.txt`), and the
  draws and frames of a run with the GPU (`tests/sys/vita/game.cmake`).

* **Another machine's build** (`-DXSPE_MACHINE=ps1`) runs its own tests
  besides the ISAs' and the core's: tests/sys/ps1 (`ps1_dev`, the MDEC
  against xps1emu's `ps1_mdecdiff`; the game runs `gamerun_ps1_disc` and
  `gamerun_ps1_game` boot Vib-Ribbon in that build's binary and compare
  frame hashes). The PS3's machine tests (lv2, loader, the autotests) and
  the presenter's are left out of it. The
  GPU's tests (`psxgpu_cmd`, `psxgpu_rastdiff` against xps1emu's
  rasterizer) are an ISA's and run in every build.
  A PS5 build (`-DXSPE_MACHINE=ps5`) runs tests/sys/ps5's `ps5_load`:
  `mkps5.c` writes an executable of ours (an ELF, and the same in a SELF
  with the PS5's magic), which the binary loads, links and stops at the
  entry point of.

## Continuous integration

`.github/workflows/ci.yml` builds and tests each machine (`ps3`, `ps1`, `ps2`) on GitHub's Ubuntu runners with
Clang, on every pull request and every push to main. The GPU tests run on lavapipe, Mesa's Vulkan on the CPU.
The C is built for x86-64-v3 (`XSPE_NATIVE_CFLAGS`), not for the runner's CPU, since runners differ, against the
Vulkan headers `cpmfile.json` pins (Ubuntu's are older). CPM's sources, the built FFmpeg (`XSPE_DEPS_CACHE`)
and ccache are kept between runs.

A pull request runs the suite its change calls for. `tools/ci/suite-set.py` configures the change's tree and
its base's, reads from each what every test reads (the files and folders its command line names, ctil's
sources, what the build reads to make a generated input) and what the build reads (`ninja -t inputs`, the
configure step's files), and compares them with the changed files:

* `ps3` always runs; `ps1` and `ps2` run when a file their build or tests read changed, or one of their tests
  changed.
* The heavy tests (`HEAVY` in the script: `isel_prove`, `isel_synth`, `isel_egraph`, `isel_ppu`, `rec_enc`,
  `rec_diff`, `rec_bench`, `all_areas`, each over 5 minutes) run when a file they read changed, or their command
  line changed; the rest of the suite always runs.
* Where a test's inputs cannot be read, or there is no base, the areas decide instead (`AREA_HEAVY`,
  `AREA_SHARED`).

The choice and its reasons open each job's summary. A push to main, the `ci: full` label, a manual run with
`full`, or a change to the CI itself (`.github/`, `tools/ci/`) runs everything. `ci_suite_set` tests the
choices on fixed trees.

Tests that fail for an open issue are left out by name (`KNOWN_FAILURES` in the workflow, with the issue).
