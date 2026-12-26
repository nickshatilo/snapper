// Only move the visuals. Crop measurements and pointer targets stay in place.
const reduced = matchMedia("(prefers-reduced-motion: reduce)");
const ease = "cubic-bezier(.23, 1, .32, 1)";
let keyboard = false;
document.addEventListener("keydown", () => { keyboard = true; }, true);
document.addEventListener("pointerdown", () => { keyboard = false; }, true);
document.addEventListener("wheel", () => { keyboard = false; }, { passive: true });

function lift(element: Element | null, distance = 10, delay = 0) {
  if (!element || keyboard || reduced.matches) return;
  element.animate([
    { translate: `0 ${distance}px`, scale: .97, opacity: .65 },
    { translate: "0 0", scale: 1, opacity: 1 }
  ], { duration: 245, easing: ease, delay, fill: "backwards" });
}

// Start from an already usable page, including on deep links or with scripts disabled.
const reveal = new IntersectionObserver(entries => {
  for (const entry of entries) {
    if (!entry.isIntersecting) continue;
    reveal.unobserve(entry.target);
    if (entry.boundingClientRect.top < 0) continue;
    if (entry.target.id === "shortcuts") {
      entry.target.querySelectorAll(".keys").forEach((keys, index) => lift(keys, 7, index * 45));
    } else if (entry.target.matches(".controls")) {
      entry.target.querySelectorAll("label svg, .symbol, .delay svg, .capture svg").forEach((icon, index) => lift(icon, 7, index * 24));
    } else if (entry.target.matches("fieldset")) {
      lift(entry.target.querySelector(".feature:has(:checked) img"), 16);
    } else {
      lift(entry.target, 12);
    }
  }
}, { threshold: .22 });
document.querySelectorAll("#shortcuts, .controls, #tools fieldset, .message .window, .workflow > div").forEach(el => reveal.observe(el));

document.querySelectorAll("details").forEach(details => {
  details.addEventListener("toggle", () => {
    if (details.open) lift(details.querySelector(".peek, p"), details.matches("#shortcuts details:not(.below)") ? 8 : -5);
  });
});

document.querySelector("#theme")!.addEventListener("click", event => {
  if (keyboard || reduced.matches) return;
  (event.currentTarget as Element).querySelector("svg")!.animate([
    { transform: "rotate(-40deg) scale(.8)" }, { transform: "none" }
  ], { duration: 190, easing: ease });
});

const previews = new Map([["window", ".photo"], ["text", ".quote"], ["scroll", ".strip"]]);
document.querySelector(".demo")!.addEventListener("change", event => {
  if (!(event.target instanceof HTMLInputElement)) return;
  lift(event.target.parentElement!.querySelector("svg, .symbol"), 4);
  lift(document.querySelector(".demo .hints"), 5);
  const preview = previews.get(event.target.id);
  if (preview) lift(document.querySelector(preview));
});
document.querySelector("#tools fieldset")!.addEventListener("change", event => {
  const item = (event.target as Element).closest(".feature")!;
  lift(item.querySelector("svg"), 4);
  lift(item.querySelector("img"));
});
