const CONFIG = {
  version: 1,
  sampleRate: 44100,
  noteSeconds: 0.5,
  captureSeconds: 1.5,
  fftSize: 4096,
  fftOffsetSeconds: 0.02,
  bandEdgesHz: [500, 2000, 6000],
  masterGain: 1.4,
  drumBusGain: 0.5,
  onsetThreshold: 0.001,
  songSampleRate: 16000,
  songCaptureSeconds: 4,
  songWindowSeconds: 0.1,
  midiNote: 60,
  tempoBPM: 120,
  stepsPerQuarter: 4,
  sineFrequency: 1000
};

function hann(index, length) {
  return 0.5 * (1 - Math.cos((2 * Math.PI * index) / (length - 1)));
}

function transform(real, imag) {
  const length = real.length;
  for (let index = 1, reversed = 0; index < length; index++) {
    let bit = length >> 1;
    for (; reversed & bit; bit >>= 1) reversed ^= bit;
    reversed ^= bit;
    if (index < reversed) {
      const swapReal = real[index];
      real[index] = real[reversed];
      real[reversed] = swapReal;
      const swapImag = imag[index];
      imag[index] = imag[reversed];
      imag[reversed] = swapImag;
    }
  }
  for (let size = 2; size <= length; size <<= 1) {
    const angle = (-2 * Math.PI) / size;
    const stepReal = Math.cos(angle);
    const stepImag = Math.sin(angle);
    const half = size >> 1;
    for (let start = 0; start < length; start += size) {
      let twiddleReal = 1;
      let twiddleImag = 0;
      for (let offset = 0; offset < half; offset++) {
        const evenReal = real[start + offset];
        const evenImag = imag[start + offset];
        const oddReal = real[start + offset + half];
        const oddImag = imag[start + offset + half];
        const mixedReal = oddReal * twiddleReal - oddImag * twiddleImag;
        const mixedImag = oddReal * twiddleImag + oddImag * twiddleReal;
        real[start + offset] = evenReal + mixedReal;
        imag[start + offset] = evenImag + mixedImag;
        real[start + offset + half] = evenReal - mixedReal;
        imag[start + offset + half] = evenImag - mixedImag;
        const nextReal = twiddleReal * stepReal - twiddleImag * stepImag;
        twiddleImag = twiddleReal * stepImag + twiddleImag * stepReal;
        twiddleReal = nextReal;
      }
    }
  }
}

function bandFractions(samples, sampleRate) {
  const length = CONFIG.fftSize;
  const real = new Float64Array(length);
  const imag = new Float64Array(length);
  const offset = Math.max(0, Math.min(samples.length - 1, Math.floor(CONFIG.fftOffsetSeconds * sampleRate)));
  for (let index = 0; index < length; index++) {
    const sampleIndex = offset + index;
    const sample = sampleIndex < samples.length ? samples[sampleIndex] : 0;
    real[index] = sample * hann(index, length);
  }
  transform(real, imag);
  const edges = CONFIG.bandEdgesHz;
  const energy = [0, 0, 0, 0];
  for (let bin = 1; bin < length / 2; bin++) {
    const frequency = (bin * sampleRate) / length;
    const power = real[bin] * real[bin] + imag[bin] * imag[bin];
    let band = edges.length;
    for (let edge = 0; edge < edges.length; edge++) {
      if (frequency < edges[edge]) {
        band = edge;
        break;
      }
    }
    energy[band] += power;
  }
  const total = energy[0] + energy[1] + energy[2] + energy[3];
  if (total === 0) return [0, 0, 0, 0];
  return energy.map((value) => value / total);
}

function amplitudeMetrics(samples) {
  let sum = 0;
  let peak = 0;
  for (let index = 0; index < samples.length; index++) {
    const value = samples[index];
    sum += value * value;
    const magnitude = Math.abs(value);
    if (magnitude > peak) peak = magnitude;
  }
  const rms = Math.sqrt(sum / samples.length);
  const floor = 1e-12;
  return {
    rmsDB: 20 * Math.log10(Math.max(rms, floor)),
    peakDB: 20 * Math.log10(Math.max(peak, floor))
  };
}

function measured(samples, sampleRate) {
  return { ...amplitudeMetrics(samples), bands: bandFractions(samples, sampleRate) };
}

function sineSamples(frequency, seconds, sampleRate) {
  const frames = Math.ceil(seconds * sampleRate);
  const samples = new Float32Array(frames);
  for (let index = 0; index < frames; index++) {
    samples[index] = Math.sin((2 * Math.PI * frequency * index) / sampleRate);
  }
  return samples;
}

function seedDrumNoise() {
  let state = 12345;
  Math.random = () => {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    return state / 0x7fffffff;
  };
}

async function renderOffline(seconds, sampleRate, masterGain, schedule) {
  const frames = Math.ceil(seconds * sampleRate);
  const context = new OfflineAudioContext(1, frames, sampleRate);
  const master = context.createGain();
  master.gain.value = masterGain;
  master.connect(context.destination);
  schedule(context, master);
  return (await context.startRendering()).getChannelData(0);
}

function onsetSeconds(samples, sampleRate) {
  const threshold = CONFIG.onsetThreshold;
  for (let index = 0; index < samples.length; index++) {
    if (Math.abs(samples[index]) >= threshold) return index / sampleRate;
  }
  return null;
}

function windowRMSDB(samples, sampleRate) {
  const width = Math.max(1, Math.round(CONFIG.songWindowSeconds * sampleRate));
  const windows = [];
  for (let start = 0; start + width <= samples.length; start += width) {
    let sum = 0;
    for (let index = start; index < start + width; index++) {
      const value = samples[index];
      sum += value * value;
    }
    const rms = Math.sqrt(sum / width);
    windows.push(20 * Math.log10(Math.max(rms, 1e-12)));
  }
  return windows;
}

async function renderReference() {
  if (typeof SQ1 === "undefined" || typeof OfflineAudioContext === "undefined") {
    throw new Error("sq1-player.js and OfflineAudioContext are required");
  }
  seedDrumNoise();
  const sine = measured(sineSamples(CONFIG.sineFrequency, CONFIG.captureSeconds, CONFIG.sampleRate), CONFIG.sampleRate);
  const instruments = [];
  for (let index = 0; index < SQ1.INSTRUMENTS.length; index++) {
    if (index % 16 === 0) console.log(`instrument ${index}`);
    const samples = await renderOffline(CONFIG.captureSeconds, CONFIG.sampleRate, CONFIG.masterGain, (context, master) => {
      SQ1.voiceNote(context, master, index, CONFIG.midiNote, 0, CONFIG.noteSeconds, 1, 0, null, null);
    });
    instruments.push({
      index,
      noise: !!SQ1.INSTRUMENTS[index].noise,
      ...measured(samples, CONFIG.sampleRate)
    });
  }
  const drums = [];
  for (let index = 0; index < 8; index++) {
    console.log(`drum ${index}`);
    const samples = await renderOffline(CONFIG.captureSeconds, CONFIG.sampleRate, CONFIG.masterGain, (context, master) => {
      const bus = context.createGain();
      bus.gain.value = CONFIG.drumBusGain;
      bus.connect(master);
      SQ1.drumHit(context, bus, index, 0);
    });
    drums.push({ index, ...measured(samples, CONFIG.sampleRate) });
  }
  const songs = [];
  for (const song of SONGS) {
    console.log(`song ${song.name}`);
    const decoded = SQ1.decodeText(song.text);
    const headroom = await SQ1.headroom(decoded);
    const total = SQ1.songLength(decoded);
    const stepSeconds = 60 / decoded.bpm / decoded.spq;
    const passSeconds = (SQ1.swungStep(decoded, total) - SQ1.swungStep(decoded, 0)) * stepSeconds;
    const samples = await renderOffline(
      CONFIG.songCaptureSeconds,
      CONFIG.songSampleRate,
      CONFIG.masterGain,
      (context, master) => {
        SQ1.play(context, decoded, master, 0);
      }
    );
    songs.push({
      name: song.name,
      text: song.text,
      headroom,
      passSeconds,
      onsetSeconds: onsetSeconds(samples, CONFIG.songSampleRate),
      windowRMSDB: windowRMSDB(samples, CONFIG.songSampleRate)
    });
  }
  return JSON.stringify({
    ...CONFIG,
    sineCheck: { frequency: CONFIG.sineFrequency, ...sine },
    instruments,
    drums,
    songs
  });
}
