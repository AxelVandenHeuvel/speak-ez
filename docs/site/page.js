// Start from the poster, then hand playback and keyboard control to the browser.
const video = document.querySelector("video");
const playButton = document.querySelector(".player button");
video.controls = false;
playButton.hidden = false;

function playDemo(event) {
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  playButton.hidden = true;
  video.controls = true;
  if (video.ended) video.currentTime = 0;
  // Focus after the link has navigated so Space pauses the video immediately.
  requestAnimationFrame(() => video.focus());
  // The native play button remains available if autoplay is restricted.
  video.play().catch(() => {});
}

playButton.addEventListener("click", playDemo);
document.querySelector(".watch").addEventListener("click", playDemo);

const copyLink = document.querySelector(".copy-link");
const feedback = document.querySelector(".copy-feedback");
if (navigator.clipboard?.writeText) {
  copyLink.hidden = false;
  copyLink.addEventListener("click", async () => {
    const url = document.querySelector('link[rel="canonical"]').href;
    try {
      await navigator.clipboard.writeText(url);
      feedback.textContent = "Link copied.";
    } catch {
      feedback.textContent = url;
    }
  });
}
