import { playShutter } from "./shutter";

// The demo only reads its own photos. No screen or clipboard permissions.
const demo = document.querySelector<HTMLFieldSetElement>(".demo")!;
const scene = demo.querySelector<HTMLElement>(".scene")!;
const art = scene.querySelector<HTMLImageElement>(".art")!;
const frame = scene.querySelector<HTMLElement>(".selection")!;
const dimensions = frame.querySelector<HTMLElement>("#dimensions")!;
const locationButton = demo.querySelector<HTMLButtonElement>(".location")!;
const capture = demo.querySelector<HTMLButtonElement>(".capture")!;
const result = demo.querySelector<HTMLElement>(".result")!;
const canvas = result.querySelector("canvas")!;
const textResult = result.querySelector<HTMLElement>(".text-result")!;
const save = result.querySelector("a")!;
const again = result.querySelector<HTMLButtonElement>(".again")!;
const pin = result.querySelector<HTMLButtonElement>(".pin")!;
const printCard = result.querySelector<HTMLButtonElement>(".print")!;
const lens = scene.querySelector<HTMLElement>(".lens")!;
const glass = lens.querySelector("canvas")!;
const countdown = demo.querySelector<HTMLElement>(".countdown")!;
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const controls = demo.querySelector<HTMLElement>(".controls")!;
const delay = controls.querySelector("select")!;
const finished = demo.querySelector<HTMLElement>("#finished")!;
const strip = scene.querySelector<HTMLElement>(".strip")!;
const prints = [...strip.querySelectorAll("img")];
const mode = () => demo.querySelector<HTMLInputElement>("input:checked")!.id;

let timer: number | undefined;
let locationIndex = 0;
let frameNumber = 1;
let exportURL: string | undefined;
let revision = 0;
let drag: { id: number, x: number, y: number, corner: string } | undefined;

const initial = { left: .28, top: .135, width: .44, height: .44 };
let box = { ...initial };
// What someone chose, or the start. A small page squeezes the box, and this
// brings it back once there is room again.
let chosen = { ...initial };
const clamp = (n: number, min: number, max: number) => Math.min(max, Math.max(min, n));

// Map the normalized window to the centered, cover-fitted source image.
// Use the same rounded edges for the readout and the exported PNG.
function crop(region = box) {
  const { width, height } = scene.getBoundingClientRect();
  const scale = Math.max(width / art.naturalWidth, height / art.naturalHeight);
  const w = width / scale;
  const h = height / scale;
  const x = (fraction: number) => Math.round((art.naturalWidth - w) / 2 + fraction * w);
  const y = (fraction: number) => Math.round((art.naturalHeight - h) / 2 + fraction * h);
  const left = x(region.left);
  const top = y(region.top);
  return { left, top, width: x(region.left + region.width) - left, height: y(region.top + region.height) - top };
}

// Keep the corner grips reachable above the palette and below the scene switch.
function limits() {
  const height = scene.clientHeight;
  const top = (locationButton.offsetTop + locationButton.offsetHeight + 8) / height;
  const bottom = (controls.offsetTop - 9) / height;
  return { top, bottom, minWidth: 126 / scene.clientWidth, minHeight: Math.min(80 / height, bottom - top) };
}

function drawFrame() {
  if (!scene.clientWidth || !scene.clientHeight) return;
  const sample = art.naturalWidth ? crop() : undefined;
  const inside = (limits().bottom - box.top - box.height) * scene.clientHeight < 38;
  frame.style.left = box.left * 100 + "%";
  frame.style.top = box.top * 100 + "%";
  frame.style.width = box.width * 100 + "%";
  frame.style.height = box.height * 100 + "%";
  frame.classList.toggle("inside", inside);
  if (sample) {
    const label = sample.width + " × " + sample.height + " px";
    if (dimensions.textContent !== label) dimensions.textContent = label;
  }
}

function adjust(dx: number, dy: number, corner: string) {
  const { top, bottom: limit, minWidth, minHeight } = limits();
  if (!corner) {
    box.left = clamp(box.left + dx, 0, 1 - box.width);
    box.top = clamp(box.top + dy, top, limit - box.height);
  } else {
    const right = box.left + box.width;
    const bottom = box.top + box.height;
    if (corner.includes("w")) {
      box.left = clamp(box.left + dx, 0, right - minWidth);
      box.width = right - box.left;
    } else {
      box.width = clamp(box.width + dx, minWidth, 1 - box.left);
    }
    if (corner.includes("n")) {
      box.top = clamp(box.top + dy, top, bottom - minHeight);
      box.height = bottom - box.top;
    } else {
      box.height = clamp(box.height + dy, minHeight, limit - box.top);
    }
  }
  chosen = { ...box };
  drawFrame();
}

// Read from the same cover-fitted image as the export. Keep the glass beside
// the active handle so a finger never obscures the magnified corner.
function showCorner(corner: string) {
  if (!corner || !art.naturalWidth) return;
  const { width, height } = scene.getBoundingClientRect();
  const x = box.left + (corner.includes("e") ? box.width : 0);
  const y = box.top + (corner.includes("s") ? box.height : 0);
  const scale = Math.max(width / art.naturalWidth, height / art.naturalHeight);
  lens.hidden = false;
  const size = lens.offsetWidth;
  const narrow = width < 500;
  const left = narrow ? clamp(x * width - size / 2, 5, width - size - 5)
    : x * width + (x < .5 ? 24 : -size - 24);
  const preferred = narrow ? y * height + (y < .38 ? 18 : -size - 18) : y * height - size / 2;
  const top = clamp(preferred, 5, controls.offsetTop - size - 5);
  lens.style.transform = `translate(${left}px, ${top}px)`;
  const sourceSize = size / (3 * scale);
  const context = glass.getContext("2d")!;
  context.clearRect(0, 0, glass.width, glass.height);
  context.drawImage(art,
    art.naturalWidth / 2 + (x - .5) * width / scale - sourceSize / 2,
    art.naturalHeight / 2 + (y - .5) * height / scale - sourceSize / 2,
    sourceSize, sourceSize, 0, 0, glass.width, glass.height);
}

// A tap outside the frame recenters it without changing the selected size.
art.addEventListener("click", event => {
  if (mode() !== "area" || drag) return;
  const rect = scene.getBoundingClientRect();
  adjust((event.clientX - rect.left) / rect.width - box.left - box.width / 2,
    (event.clientY - rect.top) / rect.height - box.top - box.height / 2, "");
  frame.focus({ preventScroll: true });
  if (!reduced.matches) {
    dimensions.animate([{ scale: .94, opacity: .6 }, { scale: 1, opacity: 1 }],
      { duration: 170, easing: "cubic-bezier(.23, 1, .32, 1)" });
  }
});

frame.addEventListener("pointerdown", event => {
  if (drag || !event.isPrimary || event.button !== 0) return;
  frame.setPointerCapture(event.pointerId);
  drag = { id: event.pointerId, x: event.clientX, y: event.clientY,
    corner: (event.target as HTMLElement).dataset.corner ?? "" };
  showCorner(drag.corner);
});
frame.addEventListener("pointermove", event => {
  if (drag?.id !== event.pointerId) return;
  adjust((event.clientX - drag.x) / scene.clientWidth, (event.clientY - drag.y) / scene.clientHeight, drag.corner);
  showCorner(drag.corner);
  drag.x = event.clientX;
  drag.y = event.clientY;
});
frame.addEventListener("lostpointercapture", () => {
  drag = undefined;
  lens.hidden = true;
});
frame.addEventListener("keydown", event => {
  if (event.key === "Escape" && timer === undefined) {
    chosen = { ...initial };
    fitFrame();
  } else if (event.key === "Enter") {
    event.preventDefault();
    capture.click();
  } else {
    const dx = Number(event.key === "ArrowRight") - Number(event.key === "ArrowLeft");
    const dy = Number(event.key === "ArrowDown") - Number(event.key === "ArrowUp");
    if (!dx && !dy) return;
    event.preventDefault();
    adjust(dx * 8 / scene.clientWidth, dy * 8 / scene.clientHeight, event.shiftKey ? "se" : "");
  }
});

art.addEventListener("load", drawFrame);
function fitFrame() {
  if (!scene.clientWidth || !scene.clientHeight) return;
  const { top, bottom, minHeight, minWidth } = limits();
  box = { ...chosen };
  box.width = clamp(box.width, minWidth, 1);
  box.height = clamp(box.height, minHeight, bottom - top);
  box.top = clamp(box.top, top, bottom - box.height);
  box.left = clamp(box.left, 0, 1 - box.width);
  drawFrame();
}
const resize = new ResizeObserver(fitFrame);
[scene, controls, locationButton].forEach(element => resize.observe(element));

function reset() {
  revision++;
  window.clearInterval(timer);
  timer = undefined;
  countdown.hidden = true;
  lens.hidden = true;
  if (drag && frame.hasPointerCapture(drag.id)) frame.releasePointerCapture(drag.id);
  result.hidden = true;
  finished.textContent = "";
  scene.inert = controls.inert = locationButton.inert = false;
  capture.disabled = false;
  capture.querySelector("span")!.textContent = "Capture";
  if (exportURL) URL.revokeObjectURL(exportURL);
  exportURL = undefined;
  save.removeAttribute("href");
  fitFrame();
}

demo.addEventListener("change", () => {
  delay.previousElementSibling!.textContent = delay.value === "0" ? "" : delay.value + "s";
  reset();
});
// WebKit can return focus to the document after a download.
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && (!result.hidden || timer !== undefined) && !document.querySelector("dialog[open]")) {
    reset();
    capture.focus({ preventScroll: true });
  }
});
demo.addEventListener("keydown", event => {
  if (!result.hidden || event.target === delay || event.metaKey || event.ctrlKey || event.altKey) return;
  if (/^[1-5]$/.test(event.key)) {
    const option = demo.querySelectorAll<HTMLInputElement>("input")[Number(event.key) - 1];
    option.click();
    option.focus({ preventScroll: true });
  } else if (event.key === "Enter" && event.target instanceof HTMLInputElement) {
    event.preventDefault();
    capture.click();
  }
});
again.addEventListener("click", () => {
  reset();
  capture.focus({ preventScroll: true });
});
locationButton.addEventListener("click", () => {
  locationIndex = (locationIndex + 1) % prints.length;
  const next = prints[locationIndex];
  locationButton.setAttribute("aria-label", "Change scene. Currently " + next.alt);
  art.src = next.src;
  art.alt = next.alt;
  scene.querySelector<HTMLImageElement>(".window-image")!.src = next.src;
  locationButton.querySelector("span")!.textContent = scene.querySelector("mark")!.textContent = next.alt;
  strip.replaceChildren(...prints.slice(locationIndex), ...prints.slice(0, locationIndex));
  strip.scrollTop = 0;
  reset();
});

async function photograph(kind: string, token: number) {
  // A hidden, lazy image will never start decoding on its own.
  const images = kind === "scroll" ? prints : [art];
  await Promise.all(images.map(image => {
    image.loading = "eager";
    return image.decode();
  }));
  if (token !== revision) return null;
  const context = canvas.getContext("2d")!;
  if (kind === "scroll") {
    canvas.width = art.naturalWidth;
    canvas.height = prints.reduce((sum, image) => sum + image.naturalHeight, 0);
    let offset = 0;
    for (const image of strip.querySelectorAll("img")) {
      context.drawImage(image, 0, offset);
      offset += image.naturalHeight;
    }
  } else if (kind === "window") {
    canvas.width = art.naturalWidth;
    canvas.height = art.naturalHeight + 84;
    context.fillStyle = "#fffef9";
    context.fillRect(0, 0, canvas.width, 84);
    context.fillStyle = "#222220";
    context.font = "600 32px system-ui";
    context.textAlign = "center";
    context.fillText("Preview", canvas.width / 2, 54);
    ["#fe605b", "#ffbc45", "#24cb58"].forEach((color, i) => {
      context.beginPath();
      context.fillStyle = color;
      context.arc(38 + i * 36, 42, 12, 0, Math.PI * 2);
      context.fill();
    });
    context.drawImage(art, 0, 84);
  } else {
    const { left, top, width, height } = kind === "screen"
      ? crop({ left: 0, top: 0, width: 1, height: 1 }) : crop();
    canvas.width = width;
    canvas.height = height;
    context.drawImage(art, left, top, width, height, 0, 0, width, height);
  }
  return new Promise<Blob | null>(resolve => canvas.toBlob(resolve, "image/png"));
}

capture.addEventListener("click", event => {
  if (timer !== undefined) {
    reset();
    return;
  }
  let remaining = Number(delay.value);
  const pointer = event.detail > 0;
  if (!remaining) {
    void takeSample(pointer);
    return;
  }
  const tick = () => {
    capture.querySelector("span")!.textContent = "Cancel " + remaining;
    const digit = countdown.querySelector("span")!;
    digit.textContent = String(remaining);
    countdown.hidden = false;
    if (pointer && !reduced.matches) {
      digit.animate([{ scale: .85, opacity: .6 }, { scale: 1, opacity: 1 }], { duration: 165, easing: "ease-out" });
      countdown.querySelector("circle")!.animate([{ strokeDashoffset: 0 }, { strokeDashoffset: 1 }], 1000);
    }
  };
  tick();
  timer = window.setInterval(() => {
    if (--remaining) return tick();
    countdown.hidden = true;
    window.clearInterval(timer);
    timer = undefined;
    void takeSample(pointer);
  }, 1000);
});

function flipPrint(showDetails: boolean, animate: boolean) {
  printCard.classList.toggle("animate", animate);
  printCard.setAttribute("aria-pressed", String(showDetails));
  printCard.querySelector(".front")!.setAttribute("aria-hidden", String(showDetails));
  printCard.querySelector(".reverse")!.setAttribute("aria-hidden", String(!showDetails));
}

printCard.addEventListener("click", event => {
  const details = printCard.getAttribute("aria-pressed") !== "true";
  flipPrint(details, event.detail > 0);
  finished.textContent = details
    ? save.download + " · " + printCard.querySelector(".specs")!.textContent
    : "Flip the print to see file details, or save your sample.";
});

async function takeSample(pointer: boolean) {
  const token = ++revision;
  const kind = mode();
  const text = kind === "text";
  const caption = prints[locationIndex].alt;
  capture.disabled = true;
  try {
    const blob = text ? new Blob([caption], { type: "text/plain" }) : await photograph(kind, token);
    if (token !== revision) return;
    if (!blob) throw new Error("Missing image");
    exportURL = URL.createObjectURL(blob);
    save.href = exportURL;
    pin.hidden = save.hidden = false;
    save.download = "Snapper-" + frameNumber + (text ? ".txt" : ".png");
    save.textContent = text ? "Save TXT ↓" : "Save PNG ↓";
    textResult.hidden = !text;
    textResult.textContent = caption;
    canvas.hidden = text;
    printCard.disabled = false;
    flipPrint(false, false);
    printCard.querySelector(".caption em")!.textContent = text ? "Text" : kind === "scroll" ? "All scenes" : caption;
    printCard.querySelector(".serial")!.textContent = String(frameNumber).padStart(2, "0");
    printCard.querySelector(".reverse strong")!.textContent = save.download;
    const size = blob.size < 1024 ? blob.size + " B" : Math.ceil(blob.size / 1024) + " KB";
    printCard.querySelector(".specs")!.textContent = text
      ? caption.length + " characters · " + size
      : canvas.width + " × " + canvas.height + " px · " + size;
    frameNumber++;
    playShutter();
    finished.textContent = text ? "This demo uses a sample caption. Snapper reads text on your Mac."
      : "Flip the print to see file details, or save your sample.";
  } catch {
    if (token !== revision) return;
    finished.textContent = "Couldn’t render the sample. Try reloading this page.";
    flipPrint(false, false);
    printCard.disabled = true;
    pin.hidden = save.hidden = true;
    canvas.hidden = true;
    textResult.hidden = false;
    textResult.textContent = "Try again";
  } finally {
    if (token === revision) capture.disabled = false;
  }
  scene.inert = controls.inert = locationButton.inert = true;
  result.hidden = false;
  (save.hidden ? again : save).focus({ preventScroll: true });
  if (pointer && !reduced.matches) {
    printCard.animate([
      { opacity: 0, transform: "translateY(12%) rotate(0) scale(.96)" },
      { opacity: 1, transform: "translateY(0) rotate(-4deg) scale(1)" }
    ], { duration: 245, easing: "cubic-bezier(.23,1,.32,1)" });
  }
}

// Keep one small, independent copy so Back can release the full-size export.
const reference = document.querySelector<HTMLElement>(".reference")!;
const handle = reference.querySelector<HTMLButtonElement>(".move-pin")!;
const thumbnail = handle.querySelector("canvas")!;
const note = handle.querySelector("strong")!;
let grab: { id: number, x: number, y: number } | undefined;

function movePin(left: number, top: number) {
  const x = clamp(left, 20, document.documentElement.clientWidth - reference.offsetWidth - 20);
  const y = clamp(top, 20, window.innerHeight - reference.offsetHeight - 20);
  reference.style.left = x + "px";
  reference.style.top = y + "px";
}

pin.addEventListener("click", event => {
  const origin = printCard.getBoundingClientRect();
  note.hidden = textResult.hidden;
  thumbnail.hidden = canvas.hidden;
  if (canvas.hidden) {
    note.textContent = textResult.textContent;
  } else {
    const scale = Math.min(1, 480 / Math.max(canvas.width, canvas.height));
    thumbnail.width = Math.max(1, Math.round(canvas.width * scale));
    thumbnail.height = Math.max(1, Math.round(canvas.height * scale));
    thumbnail.getContext("2d")!.drawImage(canvas, 0, 0, thumbnail.width, thumbnail.height);
  }
  handle.querySelector("span")!.textContent = printCard.querySelector(".caption em")!.textContent;
  reference.hidden = false;
  movePin(reference.offsetLeft, reference.offsetTop);
  reset();
  handle.focus({ preventScroll: true });
  if (event.detail && !reduced.matches) {
    const end = reference.getBoundingClientRect();
    const x = origin.x + origin.width / 2 - end.x - end.width / 2;
    const y = origin.y + origin.height / 2 - end.y - end.height / 2;
    reference.animate([
      { transform: `translate(${x}px,${y}px) rotate(-7deg) scale(1.15)` },
      { transform: "none" }
    ], { duration: 285, easing: "cubic-bezier(.22, 1, .32, 1)" });
  }
});

function unpin() {
  reference.hidden = true;
  if (reference.contains(document.activeElement)) {
    (result.hidden ? capture : pin).focus({ preventScroll: true });
  }
}

reference.querySelector(".unpin")!.addEventListener("click", unpin);
reference.addEventListener("keydown", event => {
  if (event.key === "Escape") {
    event.stopPropagation();
    unpin();
  } else if (event.key.startsWith("Arrow")) {
    event.preventDefault();
    const step = event.shiftKey ? 40 : 10;
    movePin(reference.offsetLeft + step * (Number(event.key === "ArrowRight") - Number(event.key === "ArrowLeft")),
      reference.offsetTop + step * (Number(event.key === "ArrowDown") - Number(event.key === "ArrowUp")));
  }
});
handle.addEventListener("pointerdown", event => {
  if (!event.isPrimary || event.button !== 0) return;
  reference.getAnimations().forEach(animation => animation.cancel());
  handle.setPointerCapture(event.pointerId);
  grab = { id: event.pointerId, x: event.clientX - reference.offsetLeft, y: event.clientY - reference.offsetTop };
});
handle.addEventListener("pointermove", event => {
  if (grab?.id === event.pointerId) movePin(event.clientX - grab.x, event.clientY - grab.y);
});
handle.addEventListener("lostpointercapture", () => { grab = undefined; });
window.addEventListener("resize", () => {
  if (!reference.hidden) movePin(reference.offsetLeft, reference.offsetTop);
});
