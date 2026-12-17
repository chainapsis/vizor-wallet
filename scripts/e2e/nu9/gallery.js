const dialog = document.querySelector("dialog");
const byId = (id) => document.getElementById(id);
let links = [];
let index = 0;
let video;

const layout = byId("layout");
layout.hidden = false;
layout.onclick = () => {
  const large = byId("flows").classList.toggle("large");
  layout.setAttribute("aria-pressed", String(large));
};

function show(i) {
  if (i < 0 || i >= links.length) return;
  index = i;
  const link = links[index];
  const title = link.closest(".card").querySelector("h2").textContent + " · " + link.textContent;
  byId("frame-title").textContent = title;
  // Changing src in place can leave the last wallet's QR under the new title.
  // Each response updates only its own preview, even if it arrives out of order.
  const status = document.createElement("span");
  status.setAttribute("role", "status");
  status.textContent = "Loading keyframe…";
  const still = new Image();
  still.id = "still";
  still.alt = title;
  still.hidden = true;
  still.onload = () => {
    status.remove();
    still.hidden = false;
  };
  still.onerror = () => {
    status.textContent = "Could not load this keyframe. Select Play from here to watch this step.";
  };
  byId("preview").replaceChildren(still, status);
  still.src = link.href;
  byId("open").href = link.href;
  byId("open").download = link.dataset.filename;
  byId("back").disabled = index === 0;
  byId("forward").disabled = index === links.length - 1;
}

for (const item of document.querySelectorAll("video")) {
  item.addEventListener("play", () => {
    for (const other of document.querySelectorAll("video")) {
      if (item !== other) other.pause();
    }
  });
}
for (const link of document.querySelectorAll(".thumb")) {
  link.addEventListener("click", (event) => {
    if (!dialog.showModal || event.ctrlKey || event.metaKey || event.shiftKey) return;
    event.preventDefault();
    video = link.closest(".card").querySelector("video");
    video.pause();
    links = [...link.parentElement.querySelectorAll("a")];
    show(links.indexOf(link));
    dialog.showModal();
  });
}
byId("back").onclick = () => show(index - 1);
byId("forward").onclick = () => show(index + 1);
byId("close").onclick = () => dialog.close();
dialog.onkeydown = (event) => {
  if (event.key === "ArrowLeft") show(index - 1);
  if (event.key === "ArrowRight") show(index + 1);
};
byId("jump").onclick = () => {
  dialog.close();
  video.currentTime = Number(links[index].dataset.time);
  video.scrollIntoView({block: "center"});
  video.play().catch(() => video.focus());
};
