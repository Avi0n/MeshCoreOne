# MeshSeq upstream sync

MC1 plays MeshSeq with its own `AVAudioEngine` synth. Codec revision 4 and the reference recipes are pinned in `upstream.json`. When meshseq publishes a new release, update that pin only after the checks below pass.

`upstream.json` records the repo, tag, immutable commit, and SHA-256 hashes of `SPEC.md`, `site/sq1-player.js`, and `test-vectors.json`. Tags can be renamed. The commit is the pin.

## Check Swift against a release

```sh
node scripts/meshseq/check_parity.mjs --ref v1.0.0
```

The checker fetches that ref with `gh` and compares it to the Swift codec tables. It exits non-zero when any of these differ:

- `MC1Services/Tests/MC1ServicesTests/Fixtures/meshseq-test-vectors.json` is not the same bytes as upstream `test-vectors.json`
- any of the 128 instrument recipes or `INSTRUMENT_LEVEL` values
- `VOICE_PHASE`, `MASTER`, `DRUM_LEVEL`, `CEILING`, `HEAD_MARGIN`, `SOFT_GAIN`, `FAST_MS`, `FAST_MIN`, `MAX_SECONDS`, `MIN_LOOP_SECONDS`, `DATAGRAM_TYPE`, or `FORMAT_BYTE`

`--print-pin` writes the fetched commit and hashes as JSON. Use that object to replace `upstream.json` after the tests pass. If the fetched commit differs from the pin, the checker still compares Swift to the fetched files and says the pin is stale.

To check local copies instead of `gh`:

```sh
node scripts/meshseq/check_parity.mjs \
  --player tmp/meshseq-upstream/sq1-player.js \
  --vectors tmp/meshseq-upstream/test-vectors.json
```

## Regenerate the audio fixture

`meshseq-synth-reference.json` stores loudness and spectrum measurements from `sq1-player.js` in WebKit. The unit tests render the same notes with `MeshSeqSynthStream` and compare those measurements. They do not launch WebKit.

Download the pinned player, then compile and run the generator:

```sh
mkdir -p tmp/meshseq-upstream
gh api "repos/gurton-thego/meshseq/contents/site/sq1-player.js?ref=COMMIT" --jq .content \
  | base64 -d > tmp/meshseq-upstream/sq1-player.js

xcrun --sdk macosx swiftc -parse-as-library -framework AppKit -framework WebKit -framework CryptoKit \
  scripts/meshseq/generate_synth_reference.swift \
  -o tmp/meshseq-generate-synth-reference

tmp/meshseq-generate-synth-reference \
  --player tmp/meshseq-upstream/sq1-player.js \
  --vectors MC1Services/Tests/MC1ServicesTests/Fixtures/meshseq-test-vectors.json \
  --metrics scripts/meshseq/reference_metrics.js \
  --output MC1Services/Tests/MC1ServicesTests/Fixtures/meshseq-synth-reference.json \
  --commit COMMIT
```

The generator's default metrics path is next to the binary. Pass `--metrics` when the binary is in `tmp/`.

Regenerate the fixture when `sq1-player.js` synth output changes, or when `reference_metrics.js` changes what it measures. Bump `referenceFixtureVersion` when the measurement definition changes. Do not widen `MeshSeqReferenceParityTests` tolerances to hide a synth difference. The bounds already cover three known gaps: saw and square RMS within 2 dB of Web Audio's Fourier oscillator, song headroom within 3 dB when a noise hat sets the peak, and 8 dB on windows quieter than -40 dB. A missing wavetable normalization or a wrong filter Q moves loudness by much more.

## What to do for a new release

1. Read `scripts/meshseq/upstream.json` and diff `PINNED...TARGET` with `gh api repos/gurton-thego/meshseq/compare/PINNED...TARGET`.
2. Docs, the web editor, or `meshseq.py` alone do not change bytes MC1 decodes or plays. Update the pin if you want the manifest to name the new tag, and stop.
3. If `test-vectors.json` or `SPEC.md` changed, copy the new vectors over the fixture, update the Swift decoder until `node scripts/meshseq/check_parity.mjs --ref TARGET` passes, and run `make test-services`.
4. If `site/sq1-player.js` changed the decoder, recipes, or synth constants, apply those changes in `MC1Services/Sources/MC1Services/Utilities/MeshSeq/`, rerun the checker, regenerate the audio fixture, and run `make test-services`.
5. Replace `upstream.json` with the `--print-pin` output only after the checker and tests pass.

`MeshSeqReferenceParityTests` checks the frozen fixture. `check_parity.mjs` checks the recipe tables. Neither one is a substitute for the other.
