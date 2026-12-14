// Generate a short two-part shutter click once, after an explicit opt-in.
let audio: AudioContext | undefined;
let sample: AudioBuffer | undefined;

function makeClick(context: AudioContext) {
  const rate = context.sampleRate;
  const buffer = context.createBuffer(1, Math.ceil(rate * .14), rate);
  const channel = buffer.getChannelData(0);
  for (const [start, frequency, volume] of [[0, 660, .15], [.052, 360, .09]]) {
    const offset = Math.floor(start * rate);
    for (let i = 0; i < .08 * rate; i++) {
      const t = i / rate;
      const snap = (Math.random() * 2 - 1) * Math.exp(-180 * t);
      const body = Math.sin(2 * Math.PI * frequency * t) * Math.exp(-92 * t);
      channel[offset + i] += (snap + .55 * body) * volume;
    }
  }
  return buffer;
}

const sound = document.querySelector<HTMLButtonElement>(".sound")!;
sound.hidden = !window.AudioContext;
sound.addEventListener("click", async () => {
  if (sound.getAttribute("aria-pressed") === "true") {
    sound.setAttribute("aria-pressed", "false");
    return;
  }
  try {
    audio ??= new AudioContext();
    sample ??= makeClick(audio);
    sound.setAttribute("aria-pressed", "true");
    if (audio.state !== "running") await audio.resume();
    playShutter();
  } catch {
    sound.setAttribute("aria-pressed", "false");
    sound.title = "Audio unavailable";
  }
});

export function playShutter() {
  if (sound.getAttribute("aria-pressed") !== "true" || audio?.state !== "running" || !sample) return;
  const click = audio.createBufferSource();
  click.buffer = sample;
  click.connect(audio.destination);
  click.start();
}
