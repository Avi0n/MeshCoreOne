#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const pinPath = resolve(root, "scripts/meshseq/upstream.json");
const swiftTablesPath = resolve(
  root,
  "MC1Services/Sources/MC1Services/Utilities/MeshSeq/Synth/MeshSeqInstrumentTables.swift"
);
const swiftConstantsPath = resolve(
  root,
  "MC1Services/Sources/MC1Services/Utilities/MeshSeq/Synth/MeshSeqSynthConstants.swift"
);
const swiftSongPath = resolve(root, "MC1Services/Sources/MC1Services/Utilities/MeshSeq/MeshSeqSong.swift");
const swiftCodecPath = resolve(root, "MC1Services/Sources/MC1Services/Utilities/MeshSeq/MeshSeqCodec.swift");
const swiftTransportPath = resolve(root, "MC1Services/Sources/MC1Services/Utilities/MeshSeq/MeshSeqTransport.swift");
const fixtureVectorsPath = resolve(root, "MC1Services/Tests/MC1ServicesTests/Fixtures/meshseq-test-vectors.json");

const failures = [];

function fail(message) {
  failures.push(message);
}

function sha256(bytes) {
  return createHash("sha256").update(bytes).digest("hex");
}

function readFlag(argv, name) {
  const index = argv.indexOf(name);
  if (index < 0) return null;
  const value = argv[index + 1];
  if (!value || value.startsWith("--")) {
    throw new Error(`${name} needs a value`);
  }
  return value;
}

function gh(args) {
  return execFileSync("gh", args, { encoding: "utf8", maxBuffer: 32 * 1024 * 1024 });
}

function fetchFile(repo, path, ref) {
  const payload = gh(["api", `repos/${repo}/contents/${path}?ref=${ref}`, "--jq", ".content"]);
  return Buffer.from(payload.replace(/\s/g, ""), "base64");
}

function fetchCommit(repo, ref) {
  return gh(["api", `repos/${repo}/commits/${ref}`, "--jq", ".sha"]).trim();
}

function declaredNumber(source, pattern, label) {
  const match = source.match(pattern);
  if (!match) {
    fail(`missing ${label}`);
    return null;
  }
  return Number(match[1]);
}

function loadPlayer(source) {
  const context = { globalThis: {} };
  vm.runInNewContext(source, context);
  const player = context.globalThis.SQ1;
  if (!player) {
    throw new Error("sq1-player.js did not publish SQ1");
  }
  return player;
}

function parseNumberList(text) {
  return text.match(/-?(?:\d+\.\d+|\.\d+|\d+)/g).map(Number);
}

function swiftCalls(source) {
  const start = source.indexOf("public static let recipes");
  const body = source.slice(start);
  const calls = [];
  let cursor = 0;
  const token = "MeshSeqInstrumentRecipe(";
  while (cursor < body.length) {
    const open = body.indexOf(token, cursor);
    if (open < 0) break;
    let depth = 0;
    let index = open + "MeshSeqInstrumentRecipe".length;
    for (; index < body.length; index++) {
      if (body[index] === "(") depth += 1;
      else if (body[index] === ")") {
        depth -= 1;
        if (depth === 0) break;
      }
    }
    calls.push(body.slice(open + token.length, index));
    cursor = index + 1;
  }
  return calls;
}

function fieldNumber(body, name) {
  const match = body.match(new RegExp(`\\b${name}:\\s*(-?[\\d.]+)`));
  return match ? Number(match[1]) : null;
}

function fieldBool(body, name) {
  const match = body.match(new RegExp(`\\b${name}:\\s*(true|false)`));
  return match ? match[1] === "true" : null;
}

function swiftRecipe(body) {
  const recipe = {
    w: "sawtooth",
    st: [],
    a: 0.005,
    d: 0.3,
    s: 0.8,
    r: 0.1,
    lp: 0,
    bp: false,
    q: null,
    fe: 0,
    ft: 0.2,
    vib: null,
    trem: null,
    bend: null,
    nz: null,
    fm: null,
    pc: null,
    dr: 0,
    echo: null,
    rev: false,
    noise: false
  };
  const waveform = body.match(/waveform:\s*\.(\w+)(?:\(\[([^\]]+)\]\))?/);
  if (waveform) {
    recipe.w = waveform[1] === "harmonics" ? parseNumberList(waveform[2]) : waveform[1];
  }
  const extras = body.match(/extraOscillators:\s*\[([^\]]*)\]/);
  if (extras && extras[1].trim()) {
    for (const entry of extras[1].matchAll(
      /\.init\(ratio:\s*(-?[\d.]+),\s*level:\s*(-?[\d.]+),\s*detuneCents:\s*(-?[\d.]+)\)/g
    )) {
      recipe.st.push([Number(entry[1]), Number(entry[2]), Number(entry[3])]);
    }
  }
  const scalars = [
    ["attack", "a"],
    ["decay", "d"],
    ["sustain", "s"],
    ["release", "r"],
    ["lowpassMultiplier", "lp"],
    ["resonance", "q"],
    ["filterEnvAmount", "fe"],
    ["filterEnvTime", "ft"],
    ["drive", "dr"]
  ];
  for (const [swiftName, key] of scalars) {
    const value = fieldNumber(body, swiftName);
    if (value !== null) recipe[key] = key === "q" ? value : value;
  }
  for (const [swiftName, key] of [
    ["isBandpass", "bp"],
    ["isReverse", "rev"],
    ["isPitchedNoise", "noise"]
  ]) {
    const value = fieldBool(body, swiftName);
    if (value !== null) recipe[key] = value;
  }
  if (fieldNumber(body, "vibratoRateHz") !== null) {
    recipe.vib = [
      fieldNumber(body, "vibratoRateHz"),
      fieldNumber(body, "vibratoDepthCents") || 0,
      fieldNumber(body, "vibratoDelay") || 0
    ];
  }
  if (fieldNumber(body, "tremoloRateHz") !== null) {
    recipe.trem = [fieldNumber(body, "tremoloRateHz"), fieldNumber(body, "tremoloDepth") || 0];
  }
  if (fieldNumber(body, "bendSemitones") !== null) {
    recipe.bend = [fieldNumber(body, "bendSemitones"), fieldNumber(body, "bendTime") || 0];
  }
  if (fieldNumber(body, "noiseLevel") !== null) {
    recipe.nz = [
      fieldNumber(body, "noiseLevel"),
      fieldNumber(body, "noiseDecay") || 0,
      fieldNumber(body, "noiseFilterMultiplier") || 0
    ];
  }
  if (fieldNumber(body, "fmRatio") !== null) {
    recipe.fm = [fieldNumber(body, "fmRatio"), fieldNumber(body, "fmIndex") || 0, fieldNumber(body, "fmDecay") || 0];
  }
  if (fieldNumber(body, "partialRatio") !== null) {
    recipe.pc = [
      fieldNumber(body, "partialRatio"),
      fieldNumber(body, "partialLevel") || 0,
      fieldNumber(body, "partialDecay") || 0
    ];
  }
  if (fieldNumber(body, "echoDelay") !== null) {
    recipe.echo = [fieldNumber(body, "echoDelay"), fieldNumber(body, "echoFeedback") || 0];
  }
  return recipe;
}

function playerRecipe(raw) {
  const vib = raw.vib ?? null;
  const trem = raw.trem ?? null;
  return {
    w: raw.w ?? "sawtooth",
    st: raw.st ?? [],
    a: raw.a ?? 0.005,
    d: raw.d ?? 0.3,
    s: raw.s ?? 0.8,
    r: raw.r ?? 0.1,
    lp: raw.lp ?? 0,
    bp: !!raw.bp,
    q: raw.q ?? null,
    fe: raw.fe ?? 0,
    ft: raw.ft ?? 0.2,
    vib: vib ? [vib[0], vib[1] ?? 0, vib[2] ?? 0] : null,
    trem: trem ? [trem[0], trem[1] ?? 0] : null,
    bend: raw.bend ?? null,
    nz: raw.nz ?? null,
    fm: raw.fm ?? null,
    pc: raw.pc ?? null,
    dr: raw.dr ?? 0,
    echo: raw.echo ?? null,
    rev: !!raw.rev,
    noise: !!raw.noise
  };
}

function close(lhs, rhs) {
  if (typeof lhs === "number" && typeof rhs === "number") return Math.abs(lhs - rhs) <= 1e-6;
  if (Array.isArray(lhs) || Array.isArray(rhs)) {
    if (!Array.isArray(lhs) || !Array.isArray(rhs) || lhs.length !== rhs.length) return false;
    return lhs.every((value, index) => close(value, rhs[index]));
  }
  return Object.is(lhs, rhs);
}

function compareRecipes(player) {
  const swift = readFileSync(swiftTablesPath, "utf8");
  const levelMatch = swift.match(/instrumentLevels:\s*\[Float\]\s*=\s*\[([\s\S]*?)\]/);
  const phaseMatch = swift.match(/voicePhaseOffsets:\s*\[Double\]\s*=\s*\[([^\]]+)\]/);
  if (!levelMatch || !phaseMatch) {
    fail("could not parse MeshSeqInstrumentTables.swift");
    return;
  }
  const swiftLevels = parseNumberList(levelMatch[1]);
  const playerLevels = playerSourceLevels(player.source);
  if (swiftLevels.length !== 128 || playerLevels.length !== 128) {
    fail(`instrument level count swift=${swiftLevels.length} player=${playerLevels.length}`);
  } else {
    for (let index = 0; index < 128; index++) {
      if (!close(swiftLevels[index], playerLevels[index])) {
        fail(`INSTRUMENT_LEVEL[${index}] swift=${swiftLevels[index]} player=${playerLevels[index]}`);
      }
    }
  }
  const playerPhase = player.source.match(/const VOICE_PHASE = \[([^\]]+)\]/);
  const swiftPhase = parseNumberList(phaseMatch[1]);
  const jsPhase = playerPhase ? parseNumberList(playerPhase[1]) : [];
  if (!close(swiftPhase, jsPhase)) {
    fail(`VOICE_PHASE swift=${JSON.stringify(swiftPhase)} player=${JSON.stringify(jsPhase)}`);
  }
  const calls = swiftCalls(swift);
  if (calls.length !== player.api.INSTRUMENTS.length) {
    fail(`recipe count swift=${calls.length} player=${player.api.INSTRUMENTS.length}`);
    return;
  }
  for (let index = 0; index < calls.length; index++) {
    const lhs = swiftRecipe(calls[index]);
    const rhs = playerRecipe(player.api.INSTRUMENTS[index]);
    for (const key of Object.keys(lhs)) {
      if (!close(lhs[key], rhs[key])) {
        fail(
          `instrument ${index} ${key} swift=${JSON.stringify(lhs[key])} player=${JSON.stringify(rhs[key])}`
        );
      }
    }
  }
}

function playerSourceLevels(source) {
  const match = source.match(/const INSTRUMENT_LEVEL = \[([^\]]+)\]/);
  return match ? parseNumberList(match[1]) : [];
}

function compareConstants(player) {
  const constants = readFileSync(swiftConstantsPath, "utf8");
  const song = readFileSync(swiftSongPath, "utf8");
  const codec = readFileSync(swiftCodecPath, "utf8");
  const transport = readFileSync(swiftTransportPath, "utf8");
  const source = player.source;
  const expected = [
    ["MASTER", declaredNumber(source, /const MASTER = ([\d.]+)/, "MASTER"), declaredNumber(constants, /outputGain: Float = ([\d.]+)/, "outputGain")],
    ["DRUM_LEVEL", player.api.DRUM_LEVEL, declaredNumber(constants, /drumLevel: Float = ([\d.]+)/, "drumLevel")],
    ["CEILING", declaredNumber(source, /const CEILING = ([\d.]+)/, "CEILING"), declaredNumber(constants, /headroomCeiling: Float = ([\d.]+)/, "headroomCeiling")],
    ["HEAD_MARGIN", declaredNumber(source, /const HEAD_MARGIN = ([\d.]+)/, "HEAD_MARGIN"), declaredNumber(constants, /headroomMargin: Float = ([\d.]+)/, "headroomMargin")],
    ["FAST_MS", player.api.FAST_MS, declaredNumber(song, /defaultFastArpMs = (\d+)/, "defaultFastArpMs")],
    ["FAST_MIN", player.api.FAST_MIN, declaredNumber(song, /minimumFastArpMs = (\d+)/, "minimumFastArpMs")],
    ["MAX_SECONDS", player.api.MAX_SECONDS, declaredNumber(song, /maxSequenceSeconds: Double = ([\d.]+)/, "maxSequenceSeconds")],
    ["MIN_LOOP_SECONDS", player.api.MIN_LOOP_SECONDS, declaredNumber(song, /minLoopSeconds: Double = ([\d.]+)/, "minLoopSeconds")],
    ["SOFT_GAIN", player.api.SOFT_GAIN, declaredNumber(song, /softHitGain: Double = ([\d.]+)/, "softHitGain")],
    ["DATAGRAM_TYPE", player.api.DATAGRAM_TYPE, declaredNumber(transport, /applicationDataType: UInt16 = (0x[0-9A-Fa-f]+|\d+)/, "applicationDataType")]
  ];
  for (const [name, playerValue, swiftValue] of expected) {
    if (playerValue === null || swiftValue === null) continue;
    if (!close(Number(playerValue), Number(swiftValue))) {
      fail(`${name} swift=${swiftValue} player=${playerValue}`);
    }
  }
  const revision = declaredNumber(source, /const REV = (\d+)/, "REV");
  const format = source.match(/FORMAT_BYTE = ([^,\n]+)/);
  let formatByte = null;
  if (format && revision !== null) {
    const expression = format[1].trim();
    if (expression === "0x40 | REV") formatByte = 0x40 | revision;
    else if (/^0x[0-9a-fA-F]+$/.test(expression)) formatByte = Number(expression);
    else fail(`unrecognized FORMAT_BYTE expression ${expression}`);
  }
  const swiftFormat = declaredNumber(codec, /formatByte: UInt8 = (0x[0-9A-Fa-f]+|\d+)/, "formatByte");
  if (formatByte !== null && swiftFormat !== null && formatByte !== swiftFormat) {
    fail(`FORMAT_BYTE swift=${swiftFormat} player=${formatByte}`);
  }
}

function sameBytes(lhs, rhs, label) {
  if (Buffer.compare(lhs, rhs) !== 0) {
    fail(`${label} is not byte-for-byte identical (${lhs.length} vs ${rhs.length} bytes)`);
  }
}

function printPin(pin) {
  process.stdout.write(`${JSON.stringify(pin, null, 2)}\n`);
}

const argv = process.argv.slice(2);
const printOnly = argv.includes("--print-pin");
const pin = JSON.parse(readFileSync(pinPath, "utf8"));
const ref = readFlag(argv, "--ref") ?? pin.tag;
const playerPath = readFlag(argv, "--player");
const vectorsPath = readFlag(argv, "--vectors");

let playerBytes;
let vectorBytes;
let specBytes = null;
let commit = null;

if (playerPath || vectorsPath) {
  if (!playerPath || !vectorsPath) throw new Error("pass both --player and --vectors, or neither");
  playerBytes = readFileSync(playerPath);
  vectorBytes = readFileSync(vectorsPath);
} else {
  commit = fetchCommit(pin.repo, ref);
  playerBytes = fetchFile(pin.repo, "site/sq1-player.js", ref);
  vectorBytes = fetchFile(pin.repo, "test-vectors.json", ref);
  specBytes = fetchFile(pin.repo, "SPEC.md", ref);
  const fetched = {
    repo: pin.repo,
    tag: ref,
    commit,
    specSHA256: sha256(specBytes),
    sq1PlayerSHA256: sha256(playerBytes),
    testVectorsSHA256: sha256(vectorBytes),
    referenceFixtureVersion: pin.referenceFixtureVersion
  };
  if (printOnly) printPin(fetched);
  if (commit === pin.commit) {
    for (const key of ["specSHA256", "sq1PlayerSHA256", "testVectorsSHA256"]) {
      if (fetched[key] !== pin[key]) fail(`pinned ${key} does not match ${ref} (${pin[key]} vs ${fetched[key]})`);
    }
  } else if (!printOnly) {
    process.stderr.write(
      `fetched ${ref} is ${commit}, pinned commit is ${pin.commit}. Update scripts/meshseq/upstream.json after Swift matches.\n`
    );
  }
}

const playerSource = playerBytes.toString("utf8");
const player = { api: loadPlayer(playerSource), source: playerSource };
compareRecipes(player);
compareConstants(player);
sameBytes(readFileSync(fixtureVectorsPath), vectorBytes, "meshseq-test-vectors.json");

if (failures.length) {
  for (const message of failures) process.stderr.write(`${message}\n`);
  process.stderr.write(`${failures.length} parity mismatch${failures.length === 1 ? "" : "es"}\n`);
  process.exit(1);
}
process.stderr.write(`meshseq parity matches ${ref}\n`);
