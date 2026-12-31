// The page works without this file: it adds the question buttons, the Copy
// buttons and the page's own weight.
(function () {
  "use strict";
  var still = matchMedia("(prefers-reduced-motion: reduce)");

  // Ask the PC: type the question, then show its reply
  var typed = document.getElementById("typed"), timer = 0;
  var buttons = document.querySelectorAll("[data-reply]");
  function show(id) {
    buttons.forEach(function (b) {
      document.getElementById(b.dataset.reply).hidden = b.dataset.reply !== id;
    });
  }
  buttons.forEach(function (button) {
    button.addEventListener("click", function () {
      var text = button.textContent, n = 0;
      clearInterval(timer);
      buttons.forEach(function (b) { b.setAttribute("aria-pressed", String(b === button)); });
      if (still.matches) { typed.textContent = text; show(button.dataset.reply); return; }
      show("");
      typed.textContent = "";
      timer = setInterval(function () {
        typed.textContent = text.slice(0, ++n);
        if (n >= text.length) { clearInterval(timer); show(button.dataset.reply); }
      }, 28);
    });
  });

  // Copy a command
  document.querySelectorAll("[data-copy]").forEach(function (button) {
    button.addEventListener("click", function () {
      var code = button.previousElementSibling;
      function done(word) {
        button.textContent = word;
        setTimeout(function () { button.textContent = "Copy"; }, 1600);
      }
      function select() {
        getSelection().selectAllChildren(code);
        done("Selected");
      }
      if (!navigator.clipboard) { select(); return; }
      navigator.clipboard.writeText(code.textContent).then(function () { done("Copied"); }, select);
    });
  });

  // What this page weighs: compressed size of everything loaded so far
  function weigh() {
    var bytes = 0;
    performance.getEntriesByType("navigation").concat(performance.getEntriesByType("resource"))
      .forEach(function (e) { bytes += e.encodedBodySize || 0; });
    if (!bytes) return;
    document.getElementById("weight-n").textContent = Math.round(bytes / 1000) + " KB";
    document.getElementById("weight").hidden = false;
  }
  var line = document.querySelector(".bars");
  if (line && "IntersectionObserver" in window && performance.getEntriesByType) {
    new IntersectionObserver(function (seen, self) {
      if (!seen[0].isIntersecting) return;
      self.disconnect();
      if (document.readyState === "complete") weigh(); else addEventListener("load", weigh);
    }).observe(line);
  }
})();
