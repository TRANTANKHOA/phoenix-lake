// App glue — loaded AFTER the vendored phoenix.min.js and
// phoenix_live_view.js script tags (classic scripts; the LV bundle
// exposes a top-level `var LiveView`, phoenix exposes `var Phoenix`).
(function () {
  var csrf = document.querySelector("meta[name='csrf-token']");

  // UX review P1: Cmd/Ctrl+Enter runs the query (SQL-tool convention);
  // LiveView's phx-keydown payload carries no modifier flags, so the
  // detection lives here and pushes the "run" event
  var hooks = {
    RunOnModEnter: {
      mounted: function () {
        var view = this;
        this.el.addEventListener("keydown", function (e) {
          if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
            e.preventDefault();
            view.pushEvent("run", {});
          }
        });
      },
    },
  };

  hooks.Dropzone = {
    mounted: function () {
      var zone = this.el;
      var input = zone.querySelector("input[type=file]");
      var fileLabel = zone.querySelector(".dropzone-file");

      var showFile = function () {
        if (fileLabel && input.files.length) {
          var f = input.files[0];
          fileLabel.textContent = f.name + " (" + Math.ceil(f.size / 1024) + " KB)";
        }
      };

      zone.addEventListener("click", function (e) {
        if (!input.disabled && !e.target.closest("input")) input.click();
      });
      zone.addEventListener("keydown", function (e) {
        if (!input.disabled && (e.key === "Enter" || e.key === " ")) {
          e.preventDefault();
          input.click();
        }
      });
      ["dragenter", "dragover"].forEach(function (ev) {
        zone.addEventListener(ev, function (e) {
          e.preventDefault();
          if (!input.disabled) zone.classList.add("dragover");
        });
      });
      ["dragleave", "drop"].forEach(function (ev) {
        zone.addEventListener(ev, function () { zone.classList.remove("dragover"); });
      });
      zone.addEventListener("drop", function (e) {
        e.preventDefault();
        if (input.disabled) return;
        if (e.dataTransfer && e.dataTransfer.files.length) {
          input.files = e.dataTransfer.files;
          showFile();
        }
      });
      input.addEventListener("change", showFile);
    },
  };

  var socket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
    params: csrf ? { _csrf_token: csrf.content } : {},
    hooks: hooks,
  });
  socket.connect();
  window.liveSocket = socket;

  // nav: mark the link matching the current page (mockup fidelity gap).
  // LiveView's connect patch re-renders the nav, so mark both at load
  // and on LV's own page-loading-stop event (idempotent)
  var markNav = function () {
    document.querySelectorAll(".nav-links a").forEach(function (a) {
      if (a.getAttribute("href") === window.location.pathname) {
        a.classList.add("active");
      }
    });
  };
  markNav();
  window.addEventListener("phx:page-loading-stop", markNav);

  // /jobs#job_<id>: expand that row's detail (fragments never reach the
  // server, so this is client-side; guarded so a second fire can't
  // collapse it)
  var expandFromHash = function () {
    var hash = window.location.hash;
    if (!hash.startsWith("#job_")) return;
    var row = document.getElementById(hash.slice(1));
    if (row && !row.querySelector(".job-detail")) {
      row.querySelector("button[phx-click='toggle']")?.click();
    }
  };
  expandFromHash();
  window.addEventListener("phx:page-loading-stop", expandFromHash);

  // login page: autofocus the token field on EVERY render (the HTML
  // autofocus attr only fires on the initial load, not after a failed
  // login re-render — UX review P2)
  const token = document.querySelector("input[name=token]");
  if (token && !token.value) token.focus();
})();
